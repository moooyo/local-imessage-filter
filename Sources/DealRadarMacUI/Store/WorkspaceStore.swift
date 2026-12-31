import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import Observation
import os
#if canImport(AppKit)
import AppKit
#endif

/// Production `@Observable` workspace store implementing `RewardsWorkspaceContract` on top of real
/// `DealRadarCore` GRDB SQLite repositories and `MacEngineRuntime` (`DealRadarMacEngine` + `DealRadarAI`).
/// Also supports deterministic in-memory preview/test initialization via `fixedReferenceDate`.
@MainActor
@Observable
public final class WorkspaceStore: RewardsWorkspaceContract {
    public let isSyntheticPreview: Bool
    public let runtime: MacEngineRuntime?
    public let libraryRootURL: URL?

    @ObservationIgnored private let fixedReferenceDate: CivilDate?
    @ObservationIgnored private let customTimeZone: TimeZone?
    @ObservationIgnored private let sidebarBankKeysOverride: [String]?
    @ObservationIgnored private let sidebarAirlineKeysOverride: [String]?
    @ObservationIgnored private let resetHandler: (() -> (DatabaseContainer, OfferRepository, WalletRepository, SourceRepository))?
    @ObservationIgnored private let defaultSelection: (offerId: String?, trackedOfferId: String?, walletRowId: String?)

    private var activeZone: TimeZone {
        customTimeZone ?? (fixedReferenceDate != nil
            ? (TimeZone(identifier: "Asia/Shanghai") ?? .autoupdatingCurrent)
            : .autoupdatingCurrent)
    }

    public var referenceDate: CivilDate {
        fixedReferenceDate ?? CalendarPlanner.civilDate(of: Date(), in: activeZone)
    }

    func referenceDate(in timeZoneIdentifier: String) -> CivilDate {
        ISO8601Timestamp.civilDate(from: previewInstant, timeZoneIdentifier: timeZoneIdentifier)
    }

    // MARK: - Persisted Snapshots

    public private(set) var holdings: [HoldingRecord] = []
    public private(set) var userProfile = UserProfileRecord(catalogInitialized: false)
    public private(set) var activeToast: WorkspaceToast? {
        didSet {
            toastDismissTask?.cancel()
            guard let current = activeToast else { return }
            let toastID = current.id
            toastDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(6500))
                guard !Task.isCancelled, self?.activeToast?.id == toastID else { return }
                self?.activeToast = nil
            }
        }
    }
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    public private(set) var trashedOffers: [OfferRecord] = []
    public private(set) var trashedEntitlements: [EntitlementRecord] = []
    public private(set) var sourceHealthStats = SourceHealthStats(
        totalCount: 0,
        discoverPending: 0,
        discoverDone: 0,
        discoverFailed: 0,
        factPending: 0,
        factDone: 0,
        factFailed: 0,
        pendingAttachmentRetryCount: 0,
        exhaustedAttachmentCount: 0,
        latestCapturedAt: nil
    )

    // MARK: - Workspace Navigation & View State

    public var selectedSpace: PrimarySpace = .discovery
    public var selectedInstitutionKey: String? = nil
    public var institutionSpace: PrimarySpace = .discovery
    public var discoveryScope: DiscoveryScope = .discovery

    public var selectedOfferId: String? = nil
    public var offerProgrammaticScrollNonce: Int = 0
    public var selectedTrackedOfferId: String? = nil {
        didSet {
            if selectedTrackedOfferId != oldValue {
                trackingPeriodKey = nil
                trackingOccurrence = nil
            }
        }
    }
    private(set) var trackingPeriodKey: String?
    private(set) var trackingOccurrence: OccurrenceIdentity?
    public var selectedWalletRowId: String? = nil
    public var selectedBenefitRowId: String? = nil

    public private(set) var navigationBackStack: [NavigationSnapshot] = []

    public enum GlobalSearchPreviewTarget: Hashable, Sendable {
        case entitlement(id: String, contextHoldingId: String?)
        case offer(id: String)
        case tracking(offerId: String, periodKey: String?)
        case holding(id: String)
    }

    // In-place global search and independent workspace filters.
    public var globalSearchQuery: String? {
        didSet {
            if globalSearchQuery != oldValue {
                globalSearchPreviewTarget = nil
            }
        }
    }
    public var globalSearchPreviewTarget: GlobalSearchPreviewTarget? = nil
    public var isGlobalSearch: Bool { !searchTerm.isEmpty }
    private var searchTerm: String {
        (globalSearchQuery ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves the active in-place preview target during Global Search without mutating `selectedSpace`.
    /// Defaults automatically to the first matching result (`entitlements -> offers -> tracking -> holdings`).
    public var effectiveGlobalSearchPreviewTarget: GlobalSearchPreviewTarget? {
        guard isGlobalSearch else { return nil }
        let results = globalSearchResults
        guard !results.isEmpty else { return nil }
        if let explicit = globalSearchPreviewTarget {
            switch explicit {
            case .entitlement(let id, _):
                if results.entitlements.contains(where: { $0.entitlement.id == id }) { return explicit }
            case .offer(let id):
                if results.offers.contains(where: { $0.offer.id == id }) { return explicit }
            case .tracking(let offerId, _):
                if results.tracking.contains(where: { $0.offer.id == offerId }) { return explicit }
            case .holding(let id):
                if results.holdings.contains(where: { $0.holding.id == id }) { return explicit }
            }
        }
        if let first = results.entitlements.first {
            return .entitlement(id: first.entitlement.id, contextHoldingId: first.entitlement.linkedHoldingIds.first)
        }
        if let first = results.offers.first {
            return .offer(id: first.offer.id)
        }
        if let first = results.tracking.first {
            return .tracking(offerId: first.offer.id, periodKey: first.participation.periodKey)
        }
        if let first = results.holdings.first {
            return .holding(id: first.holding.id)
        }
        return nil
    }
    public var sortOrder: DiscoverySortOrder = .byTime
    public var selectedIssuerFilters: Set<String> = []
    public var selectedCategoryFilters: Set<OfferCategory> = []
    public var discoveryFitMode: DiscoveryFitMode = .defaultRelevant
    public private(set) var pendingNewArrivalOfferId: String? = nil
    public private(set) var pendingNewArrivalCount: Int = 0

    private var selectedFitFilter: FitStatus? {
        switch discoveryFitMode {
        case .eligibleOnly: .eligible
        case .pendingOnly: .pending
        case .ineligibleOnly: .ineligible
        case .defaultRelevant, .all: nil
        }
    }

    // M7 Tracking State
    public var trackingDisplayMode: TrackingDisplayMode = .list
    public var selectedTrackingPhases: Set<TrackingPhaseFilter> = []
    public var calendarYear: Int
    public var calendarMonth: Int
    public var selectedCalendarDay: CivilDate

    // M6 Wallet & Benefits State
    public var walletDisplayMode: WalletDisplayMode = .byCard
    public var selectedAirlineEntitlementId: String? = nil
    public var benefitsDisplayMode: BenefitsDisplayMode = .byStatus
    public var selectedWalletStatus: WalletStatusFilter = .current
    public var walletTodoOnly: Bool = false
    public var walletIncompleteTasksOnly: Bool = false
    public var walletRepaymentMode: Bool = false
    public var walletUnwaivedAnnualFeeOnly: Bool = false

    // Travel Benefits Lookup State (Lounge & Airport/Station Transfer)
    public private(set) var travelPrograms: [TravelProgramRecord] = []
    public private(set) var travelLounges: [TravelLoungeEntryRecord] = []
    public private(set) var travelTransfers: [TravelTransferEntryRecord] = []
    public var travelLookupKind: TravelBenefitKind = .transfer
    public var travelLookupQuery: String = ""
    public var travelLookupIssuerKey: String? = nil
    public var travelLookupStationKind: TravelStationKind? = nil
    public var selectedTravelEntryId: String? = nil

    // Operations & Consumed Messages State
    public var isRecognitionPaused: Bool = false
    public private(set) var isInitialLoading: Bool = false
    public var consumedChannel: ConsumedSourceChannel = .sms
    public var consumedOutcomeFilter: SourceConsumptionOutcome? = nil
    public var consumedFlaggedOnly: Bool = false

    // Private persisted caches
    private var offers: [OfferRecord] = []
    private var participations: [ParticipationRecord] = []
    private var entitlements: [EntitlementRecord] = []
    private var pendingSources: [SourceRecord] = []
    private var revision: Int = 0
    public var stateVersion: Int { revision }
    public private(set) var sourcesStateVersion: Int = 0

    @ObservationIgnored private var container: DatabaseContainer
    @ObservationIgnored private var offerRepo: OfferRepository
    @ObservationIgnored private var walletRepo: WalletRepository
    @ObservationIgnored private var sourceRepo: SourceRepository
    @ObservationIgnored private var travelRepo: TravelBenefitRepository
    @ObservationIgnored private let searchEngine = LocalSearchEngine()
    @ObservationIgnored private let catalog: WorkspaceDisplayCatalog
    @ObservationIgnored private var consumedUndoIds: Set<String> = []
    @ObservationIgnored private var mutationSequence: Int = 0
    @ObservationIgnored private var newArrivalSequence: Int = 0

    // Memoized derived projection caches (invalidated when `revision` or relevant inputs change)
    private struct CalendarEventsCacheKey: Equatable {
        let revision: Int
        let year: Int
        let month: Int
        let institutionKey: String?
        let phases: Set<TrackingPhaseFilter>
    }
    private struct DiscoveryProjectionCacheKey: Hashable {
        let revision: Int
        let refDay: CivilDate
        let isCardApplyTab: Bool
        let scope: DiscoveryScope
        let institutionKey: String?
        let fitMode: DiscoveryFitMode
        let sortOrder: DiscoverySortOrder
        let issuerFilters: Set<String>
        let categoryFilters: Set<OfferCategory>
    }
    private struct WalletGroupsCacheKey: Equatable {
        let revision: Int
        let refDay: CivilDate
        let statusFilter: WalletStatusFilter?
        let institutionKey: String?
        let unwaivedAnnualFeeOnly: Bool
    }
    private struct BenefitGroupsCacheKey: Equatable {
        let revision: Int
        let refDay: CivilDate
        let statusFilter: WalletStatusFilter?
        let institutionKey: String?
    }
    private struct WalletExpiryCacheKey: Equatable {
        let revision: Int
        let refDay: CivilDate
        let institutionKey: String?
    }
    @ObservationIgnored private var cachedGlobalSearch: (revision: Int, term: String, results: WorkspaceSearchResults)?
    @ObservationIgnored private var cachedPendingProjection: (revision: Int, refDay: CivilDate, value: PendingProjection)?
    @ObservationIgnored private var cachedInstitutionGroups: (revision: Int, refDay: CivilDate, value: [InstitutionSidebarGroup])?
    @ObservationIgnored private var cachedFoldedOtherBankKeys: (revision: Int, refDay: CivilDate, keys: Set<String>)?
    @ObservationIgnored private var cachedSidebarBadgeCounts: (revision: Int, refDay: CivilDate, counts: [PrimarySpace: Int])?
    @ObservationIgnored private var cachedOtherPayBadge: (revision: Int, refDay: CivilDate, value: String?)?
    @ObservationIgnored private var cachedOtherBankBadge: (revision: Int, refDay: CivilDate, value: String?)?
    @ObservationIgnored private var cachedAllTrackedRows: (revision: Int, refDay: CivilDate, rows: [TrackedCampaignRow], byOfferID: [String: TrackedCampaignRow])?
    @ObservationIgnored private var cachedCalendarEvents: (key: CalendarEventsCacheKey, value: [CalendarEvent])?
    @ObservationIgnored private var cachedOfferTitlesByID: (revision: Int, map: [String: String])?
    @ObservationIgnored private var cachedOffersByID: (revision: Int, map: [String: OfferRecord])?
    @ObservationIgnored private var cachedOfferDetail: (revision: Int, refDay: CivilDate, entries: [String: OfferDetailProjection])?
    @ObservationIgnored private var cachedEntitlementDetail: (revision: Int, refDay: CivilDate, entries: [String: EntitlementDetailProjection])?
    @ObservationIgnored private var cachedSeriesDisplayNames: (revision: Int, map: [String: String])?
    @ObservationIgnored private var cachedActiveParticipationByOfferID: (revision: Int, day: CivilDate, map: [String: ParticipationRecord])?
    @ObservationIgnored private var cachedEntitlementsByLinkedOfferID: (revision: Int, map: [String: [EntitlementRecord]])?
    @ObservationIgnored private var cachedFilteredDiscovery: [DiscoveryProjectionCacheKey: [OfferSummary]] = [:]
    @ObservationIgnored private var cachedGroupedDiscovery: [DiscoveryProjectionCacheKey: [DiscoveryOfferGroup]] = [:]
    @ObservationIgnored private var cachedFlatDiscoveryRows: [DiscoveryProjectionCacheKey: [Bool: [DiscoveryListRowItem]]] = [:]
    private static let maxDiscoveryCacheEntries = 24
    @ObservationIgnored private var cachedWalletCardGroups: (key: WalletGroupsCacheKey, value: [WalletHoldingGroup])?
    @ObservationIgnored private var cachedBenefitIssuerGroups: (key: BenefitGroupsCacheKey, value: [BenefitIssuerGroup])?
    @ObservationIgnored private var cachedWalletExpiryBuckets: (key: WalletExpiryCacheKey, value: [WalletExpiryBucket])?
    @ObservationIgnored private var cachedAirlineAccounts: (revision: Int, refDay: CivilDate, key: String?, value: [AirlineAccountProjection])?
    @ObservationIgnored private var cachedDedupCandidates: (
        revision: Int,
        active: [HardCandidateFilter.PreparedCandidate],
        dismissed: [HardCandidateFilter.PreparedCandidate],
        trashed: [HardCandidateFilter.PreparedCandidate]
    )?
    @ObservationIgnored private var cachedLocalCalendar: (tzID: String, cal: Calendar)?
    @ObservationIgnored private var cachedSourceRecordsByID: [String: SourceRecord?] = [:]
    @ObservationIgnored private var cachedPosterURLByOfferID: [String: URL?] = [:]
    @ObservationIgnored private var reloadGeneration: UInt64 = 0
    @ObservationIgnored private var asyncReloadTask: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherAsyncReload: Bool = false
    @ObservationIgnored private var asyncStatsTask: Task<Void, Never>?
    @ObservationIgnored private var hasStartedProductionRuntime: Bool = false
    @ObservationIgnored private var productionStartupTask: Task<Void, Never>?
    @ObservationIgnored private var notificationReconcileTask: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherNotificationReconcile: Bool = false

    private var previewZone: TimeZone { activeZone }
    private var previewInstant: Date {
        if let fixed = fixedReferenceDate {
            return fixed.date(in: activeZone.identifier, hour: 10, minute: 15) ?? Date()
        }
        return Date()
    }
    private var manualOrigin: EntitlementOrigin { .manualMac }
    private var currentPeriodKey: String {
        let today = referenceDate
        return String(format: "%04d-%02d", today.year, today.month)
    }

    /// Creates the real on-disk production macOS store wired to `MacEngineRuntime`.
    /// Pass `deferInitialLoad: true` from `DealRadarApp.init()` so the window renders its first frame immediately
    /// while SQLite snapshot loading, search indexing, and Keychain XPC run asynchronously in `startProductionRuntime()`.
    public static func production(
        libraryRoot: URL? = nil,
        transport: (any AIInferenceTransport)? = nil,
        decisionTransport: (any AIDecisionTransport)? = nil,
        airlineClient: any AirlineMileageDirectClient = LiveAirlineMileageDirectClient(),
        airlineCredentialStore: (any AirlineCredentialStore)? = nil,
        airlineLoginAccountStore: (any AirlineLoginAccountStore)? = nil,
        silentReauthExecutor: (@MainActor (String, String, AirlineLoginAccountCredential, any AirlineCredentialStore) async -> AirlineSilentReauthOutcome)? = nil,
        notificationClient: any NotificationCenterClient = LiveNotificationCenterClient(),
        chatDBURL: URL = MessagesAdapter.defaultChatDBURL,
        defaults: UserDefaults = .standard,
        useSystemKeychain: Bool = true,
        deferInitialLoad: Bool = false
    ) throws -> WorkspaceStore {
        let root = try libraryRoot ?? DatabaseContainer.defaultLibraryRoot()
        let dbURL = root.appendingPathComponent("library.sqlite")
        let container = try DatabaseContainer(databaseURL: dbURL)
        let attachmentStore = try AttachmentStore(libraryRoot: root)
        let runtime = MacEngineRuntime(
            container: container,
            attachmentStore: attachmentStore,
            transport: transport,
            decisionTransport: decisionTransport,
            airlineClient: airlineClient,
            airlineCredentialStore: airlineCredentialStore,
            airlineLoginAccountStore: airlineLoginAccountStore,
            silentReauthExecutor: silentReauthExecutor,
            notificationClient: notificationClient,
            chatDBURL: chatDBURL,
            defaults: defaults,
            useSystemKeychain: useSystemKeychain,
            deferKeychainLoad: deferInitialLoad
        )
        return WorkspaceStore(
            container: container,
            runtime: runtime,
            libraryRootURL: root,
            isSyntheticPreview: false,
            deferInitialLoad: deferInitialLoad
        )
    }

    /// Flexible initializer supporting both production on-disk containers and deterministic preview/test containers.
    public init(
        container: DatabaseContainer,
        runtime: MacEngineRuntime? = nil,
        libraryRootURL: URL? = nil,
        isSyntheticPreview: Bool = false,
        fixedReferenceDate: CivilDate? = nil,
        timeZone: TimeZone? = nil,
        catalog: WorkspaceDisplayCatalog = .empty,
        sidebarBankKeysOverride: [String]? = nil,
        sidebarAirlineKeysOverride: [String]? = nil,
        initialSelection: (offerId: String?, trackedOfferId: String?, walletRowId: String?) = (nil, nil, nil),
        deferInitialLoad: Bool = false,
        resetHandler: (() -> (DatabaseContainer, OfferRepository, WalletRepository, SourceRepository))? = nil
    ) {
        let resolvedZone = timeZone ?? (fixedReferenceDate != nil
            ? (TimeZone(identifier: "Asia/Shanghai") ?? .autoupdatingCurrent)
            : .autoupdatingCurrent)
        let initialDate = fixedReferenceDate ?? CalendarPlanner.civilDate(of: Date(), in: resolvedZone)

        self.isSyntheticPreview = isSyntheticPreview
        self.runtime = runtime
        self.libraryRootURL = libraryRootURL
        self.fixedReferenceDate = fixedReferenceDate
        self.customTimeZone = timeZone
        self.lastLocalDay = initialDate
        self.lastZoneIdentifier = resolvedZone.identifier
        self.lastBusinessDay = ISO8601Timestamp.civilDate(
            from: fixedReferenceDate?.date(in: resolvedZone.identifier, hour: 10, minute: 15) ?? Date()
        )
        self.catalog = catalog
        self.sidebarBankKeysOverride = sidebarBankKeysOverride
        self.sidebarAirlineKeysOverride = sidebarAirlineKeysOverride
        self.defaultSelection = initialSelection
        self.resetHandler = resetHandler

        self.calendarYear = initialDate.year
        self.calendarMonth = initialDate.month
        self.selectedCalendarDay = initialDate
        self.selectedOfferId = initialSelection.offerId
        self.selectedTrackedOfferId = initialSelection.trackedOfferId
        self.selectedWalletRowId = initialSelection.walletRowId
        self.isRecognitionPaused = runtime?.isPaused ?? false

        self.container = container
        self.offerRepo = OfferRepository(container: container)
        self.walletRepo = WalletRepository(container: container)
        self.sourceRepo = SourceRepository(container: container)
        self.travelRepo = TravelBenefitRepository(container: container)

        if deferInitialLoad {
            self.isInitialLoading = true
        } else {
            reload()
            populateInitialSelectionsIfNeeded()
        }

        runtime?.attachDataChangeHandler { [weak self] in
            self?.scheduleAsyncReload()
        }
        runtime?.attachStatsChangeHandler { [weak self] in
            self?.scheduleAsyncStatsRefresh()
        }
    }

    private func populateInitialSelectionsIfNeeded() {
        if selectedOfferId == nil {
            selectedOfferId = filteredDiscoveryOffers().first?.id
        }
        if selectedTrackedOfferId == nil {
            selectedTrackedOfferId = filteredTrackedCampaigns().first?.id
        }
        if selectedWalletRowId == nil, let firstGroup = filteredWalletCardGroups().first {
            if let holding = firstGroup.holding, holding.kind == .card {
                selectedWalletRowId = "card::\(holding.id)"
            } else if let firstRow = firstGroup.rows.first {
                selectedWalletRowId = "\(firstGroup.id)::\(firstRow.entitlement.id)"
            }
        }
        if selectedBenefitRowId == nil, let firstBenefit = filteredBenefitGroups().first?.rows.first {
            selectedBenefitRowId = "benefit::\(firstBenefit.entitlement.id)"
        }
    }

    public var isEmptyLibrary: Bool {
        offers.isEmpty && holdings.isEmpty && entitlements.isEmpty
    }

    // MARK: - Computed Properties

    public var canNavigateBack: Bool { !navigationBackStack.isEmpty }

    public var backButtonTitle: String {
        if let last = navigationBackStack.last {
            return "返回 \(last.title)"
        }
        if selectedInstitutionKey != nil {
            return "返回 \(selectedSpace.title)"
        }
        return "返回上一页"
    }

    public var activeSpace: PrimarySpace {
        selectedInstitutionKey != nil ? institutionSpace : selectedSpace
    }

    public var isSelectedInstitutionAirline: Bool {
        guard let key = selectedInstitutionKey,
              let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) else {
            return false
        }
        return known.domain == .airline
    }

    public var selectedInstitutionName: String? {
        guard let key = selectedInstitutionKey else { return nil }
        if key == WorkspacePaymentGrouping.otherPaymentPlatformKey {
            return "其他支付平台"
        }
        if key == WorkspaceBankGrouping.otherBankKey {
            return "其他银行"
        }
        if let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) {
            return known.canonicalName
        }
        return displayNameForDynamicInstitutionKey(key) ?? key
    }

    private func displayNameForDynamicInstitutionKey(_ key: String) -> String? {
        for h in holdings where h.active {
            if IssuerRegistry.canonicalKey(for: h.institution) == key {
                return IssuerRegistry.canonicalName(for: h.institution)
            }
        }
        for o in offers where o.deletedAt == nil {
            if IssuerRegistry.canonicalKey(for: o.issuer) == key {
                return IssuerRegistry.canonicalName(for: o.issuer)
            }
        }
        for e in entitlements where e.deletedAt == nil {
            if IssuerRegistry.canonicalKey(for: e.issuer) == key {
                return IssuerRegistry.canonicalName(for: e.issuer)
            }
        }
        return nil
    }

    public func foldedOtherBankKeys() -> Set<String> {
        let rev = revision
        let today = referenceDate
        if let cached = cachedFoldedOtherBankKeys, cached.revision == rev, cached.refDay == today {
            return cached.keys
        }
        _ = institutionGroups()
        return cachedFoldedOtherBankKeys?.keys ?? []
    }

    public func matchesInstitution(_ rawIssuer: String, filterKey: String) -> Bool {
        let canonical = IssuerRegistry.canonicalKey(for: rawIssuer)
        if filterKey == WorkspacePaymentGrouping.otherPaymentPlatformKey {
            return WorkspacePaymentGrouping.otherPaymentPlatformKeys.contains(canonical)
        }
        if filterKey == WorkspaceBankGrouping.otherBankKey {
            return foldedOtherBankKeys().contains(canonical)
        }
        return canonical == filterKey
    }

    public var ignoredSeriesKeys: [String] {
        userProfile.ignoredSeriesKeys
    }

    public var dismissedOffers: [OfferRecord] {
        offers.filter { $0.deletedAt == nil && $0.isDismissed }
    }

    public var activeOffers: [OfferRecord] {
        offers.filter { $0.deletedAt == nil && !$0.isDismissed }
    }

    public var healthStatus: OperationsHealthStatus {
        if isRecognitionPaused {
            return .paused
        }
        if sourceHealthStats.failedCount > 0 {
            return .warning(failedCount: sourceHealthStats.failedCount)
        }
        return .healthy
    }

    public var hasActiveDiscoveryFilters: Bool {
        !selectedIssuerFilters.isEmpty
            || !selectedCategoryFilters.isEmpty
            || discoveryFitMode != .defaultRelevant
    }

    public var globalSearchResults: WorkspaceSearchResults {
        let rev = revision
        let term = searchTerm
        guard !term.isEmpty else { return WorkspaceSearchResults() }
        if let cached = cachedGlobalSearch, cached.revision == rev, cached.term == term {
            return cached.results
        }
        let results = searchEngine.searchWorkspace(
            query: term,
            scope: .global,
            catalogInitialized: userProfile.catalogInitialized,
            includeIneligible: true,
            ignoredSeriesKeys: Set(userProfile.ignoredSeriesKeys),
            now: previewInstant
        )
        cachedGlobalSearch = (rev, term, results)
        return results
    }

    public func offerTitle(id offerId: String) -> String? {
        let rev = revision
        if let cached = cachedOfferTitlesByID, cached.revision == rev {
            return cached.map[offerId]
        }
        var map: [String: String] = Dictionary(minimumCapacity: offers.count)
        for offer in offers {
            map[offer.id] = offer.title
        }
        cachedOfferTitlesByID = (rev, map)
        return map[offerId]
    }

    // MARK: - Navigation Helpers

    public func currentNavigationTitle() -> String {
        if isGlobalSearch { return "全局搜索" }
        if let name = selectedInstitutionName {
            return name
        }
        switch selectedSpace {
        case .discovery: return "发现"
        case .cardApply: return "开卡礼"
        case .tracking: return "跟踪"
        case .wallet: return "卡包"
        case .benefits: return "权益券"
        }
    }

    public func pushNavigationSnapshot(title: String? = nil) {
        let snap = NavigationSnapshot(
            space: selectedSpace,
            institutionKey: selectedInstitutionKey,
            institutionSpace: institutionSpace,
            discoveryScope: discoveryScope,
            walletDisplayMode: walletDisplayMode,
            selectedOfferId: selectedOfferId,
            selectedTrackedOfferId: selectedTrackedOfferId,
            selectedWalletRowId: selectedWalletRowId,
            selectedAirlineEntitlementId: selectedAirlineEntitlementId,
            selectedBenefitRowId: selectedBenefitRowId,
            trackingPeriodKey: trackingPeriodKey,
            trackingOccurrence: trackingOccurrence,
            globalSearchQuery: globalSearchQuery,
            title: title ?? currentNavigationTitle()
        )
        if navigationBackStack.last != snap {
            navigationBackStack.append(snap)
            if navigationBackStack.count > 24 {
                navigationBackStack.removeFirst()
            }
        }
    }

    public func navigateBack() {
        if let snap = navigationBackStack.popLast() {
            selectedSpace = snap.space
            selectedInstitutionKey = snap.institutionKey
            institutionSpace = snap.institutionSpace
            discoveryScope = snap.discoveryScope
            walletDisplayMode = snap.walletDisplayMode
            selectedOfferId = snap.selectedOfferId
            selectTrackingDetail(snap.selectedTrackedOfferId, periodKey: snap.trackingPeriodKey, occurrence: snap.trackingOccurrence)
            selectedWalletRowId = snap.selectedWalletRowId
            selectedAirlineEntitlementId = snap.selectedAirlineEntitlementId
            selectedBenefitRowId = snap.selectedBenefitRowId
            globalSearchQuery = snap.globalSearchQuery
        } else if selectedInstitutionKey != nil {
            selectedInstitutionKey = nil
        }
    }

    public func openSpace(_ space: PrimarySpace) {
        // Primary spaces are peers. Only drill-down routes create a Back destination.
        navigationBackStack.removeAll()
        selectTrackingDetail(selectedTrackedOfferId)
        selectedInstitutionKey = nil
        selectedSpace = space
        endGlobalSearch()
        if space == .discovery || space == .cardApply {
            let visible = filteredDiscoveryOffers()
            if let current = selectedOfferId, visible.contains(where: { $0.id == current }) {
                // keep current selection
            } else {
                selectedOfferId = visible.first?.id
            }
        } else if space == .wallet {
            if walletDisplayMode == .airlines {
                let accounts = airlineAccounts(forInstitutionKey: nil)
                if let current = selectedAirlineEntitlementId, accounts.contains(where: { $0.id == current }) {
                    // keep current selection
                } else {
                    selectedAirlineEntitlementId = accounts.first?.id
                }
            } else {
                let groups = filteredWalletCardGroups()
                if selectedWalletRowId == nil, let firstGroup = groups.first {
                    if let holding = firstGroup.holding, holding.kind == .card {
                        selectedWalletRowId = "card::\(holding.id)"
                    } else if let firstRow = firstGroup.rows.first {
                        selectedWalletRowId = "\(firstGroup.id)::\(firstRow.entitlement.id)"
                    }
                }
            }
        } else if space == .benefits {
            if benefitsDisplayMode == .byExpiry {
                if selectedBenefitRowId == nil, let firstRow = walletExpiryBuckets().first?.rows.first {
                    switch firstRow.source {
                    case .cardAnnualFee(let holding, _), .cardRepayment(let holding, _):
                        selectedBenefitRowId = "card::\(holding.id)"
                    case .entitlement, .airlineValidity:
                        selectedBenefitRowId = "benefit::\(firstRow.entitlementID)"
                    }
                }
            } else if selectedBenefitRowId == nil, let firstBenefit = filteredBenefitGroups().first?.rows.first {
                selectedBenefitRowId = "benefit::\(firstBenefit.entitlement.id)"
            }
        }
    }

    public func openInstitution(_ key: String) {
        openInstitution(key, fromSidebar: false)
    }

    public func openInstitution(_ key: String, fromSidebar: Bool) {
        if fromSidebar {
            navigationBackStack.removeAll()
        } else if selectedInstitutionKey != key || isGlobalSearch {
            pushNavigationSnapshot()
        }
        selectedInstitutionKey = key
        institutionSpace = .discovery
        discoveryScope = .discovery
        endGlobalSearch()
        selectedOfferId = filteredDiscoveryOffers().first?.id
    }

    public func openOffer(id: String, fromTitle: String? = nil) {
        pushNavigationSnapshot(title: fromTitle)
        endGlobalSearch()
        selectedInstitutionKey = nil
        if let target = offers.first(where: { $0.id == id && $0.deletedAt == nil }),
           target.isCardApplyOrNewMember {
            selectedSpace = .cardApply
        } else {
            selectedSpace = .discovery
        }
        selectedOfferId = id
        offerProgrammaticScrollNonce &+= 1
    }

    public func openTrackedOffer(id: String, fromTitle: String? = nil, periodKey: String? = nil,
                                 occurrence: OccurrenceIdentity? = nil) {
        pushNavigationSnapshot(title: fromTitle)
        endGlobalSearch()
        selectedInstitutionKey = nil
        selectedSpace = .tracking
        trackingDisplayMode = .list
        selectTrackingDetail(id, periodKey: periodKey, occurrence: occurrence)
    }

    func selectTrackingDetail(_ offerId: String?, periodKey: String? = nil, occurrence: OccurrenceIdentity? = nil) {
        selectedTrackedOfferId = offerId
        trackingPeriodKey = occurrence?.periodKey ?? periodKey
        trackingOccurrence = occurrence
    }

    public func openAirlineInWallet(entitlementId: String, fromTitle: String? = nil) {
        pushNavigationSnapshot(title: fromTitle)
        endGlobalSearch()
        selectedInstitutionKey = nil
        selectedSpace = .wallet
        walletDisplayMode = .airlines
        selectedAirlineEntitlementId = entitlementId
    }

    public func openEntitlement(id: String, holdingId: String? = nil, fromTitle: String? = nil) {
        if let ent = entitlements.first(where: { $0.id == id && $0.deletedAt == nil }),
           ent.family == .pointsMilesAccount {
            openAirlineInWallet(entitlementId: id, fromTitle: fromTitle)
            return
        }
        pushNavigationSnapshot(title: fromTitle)
        endGlobalSearch()
        selectedInstitutionKey = nil
        if let holdingId,
           holdings.contains(where: { $0.id == holdingId && $0.active }) {
            selectedSpace = .wallet
            walletDisplayMode = .byCard
            selectedWalletRowId = "\(holdingId)::\(id)"
            return
        }
        if let ent = entitlements.first(where: { $0.id == id && $0.deletedAt == nil }) {
            let effective = effectiveWalletEntitlement(ent)
            if !selectedWalletStatus.matches(effective.state) {
                selectedWalletStatus = switch effective.state {
                case .claimable: .claimable
                case .available: .available
                case .promised: .promised
                case .used: .used
                case .expired: .expired
                case .fulfilled: .fulfilled
                case .credited: .credited
                }
            }
        }
        selectedSpace = .benefits
        benefitsDisplayMode = .byStatus
        selectedBenefitRowId = "benefit::\(id)"
    }

    public func openHolding(id: String, fromTitle: String? = nil) {
        if let holding = holdings.first(where: { $0.id == id }),
           holding.kind != .card,
           let milesEnt = entitlements.first(where: {
               $0.family == .pointsMilesAccount && $0.deletedAt == nil && $0.linkedHoldingIds.contains(holding.id)
           }) {
            openAirlineInWallet(entitlementId: milesEnt.id, fromTitle: fromTitle)
            return
        }
        pushNavigationSnapshot(title: fromTitle)
        endGlobalSearch()
        selectedInstitutionKey = nil
        selectedSpace = .wallet
        walletDisplayMode = .byCard
        if let holding = holdings.first(where: { $0.id == id }), holding.kind == .card {
            selectedWalletRowId = "card::\(id)"
            return
        }
        if let group = walletCardGroups(statusFilter: nil, institutionKey: nil).first(where: { $0.holding?.id == id }),
           let firstRow = group.rows.first {
            selectedWalletRowId = "\(id)::\(firstRow.entitlement.id)"
        }
    }

    public func endGlobalSearch() {
        globalSearchQuery = nil
        globalSearchPreviewTarget = nil
    }

    public func resetDiscoveryFilters() {
        selectedIssuerFilters = []
        selectedCategoryFilters = []
        discoveryFitMode = .defaultRelevant
    }

    // MARK: - Read Projections

    public func institutionGroups() -> [InstitutionSidebarGroup] {
        let rev = revision
        let today = referenceDate
        if let cached = cachedInstitutionGroups, cached.revision == rev, cached.refDay == today {
            return cached.value
        }
        let ignored = Set(userProfile.ignoredSeriesKeys)
        let visibleOffers = offers.filter {
            !$0.isCardApplyOrNewMember && OfferVisibility.includes(
                $0,
                scope: .discovery,
                holdings: holdings,
                catalogInitialized: userProfile.catalogInitialized,
                ignoredSeriesKeys: ignored,
                now: previewInstant
            )
        }
        var offerCountsByKey: [String: Int] = [:]
        var dynamicMetaByKey: [String: (name: String, domain: IssuerDomain)] = [:]

        func recordDynamicMeta(rawIssuer: String) {
            let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = IssuerRegistry.canonicalKey(for: trimmed)
            guard dynamicMetaByKey[key] == nil,
                  let domain = IssuerRegistry.inferDomain(for: trimmed) else { return }
            dynamicMetaByKey[key] = (IssuerRegistry.canonicalName(for: trimmed), domain)
        }

        for h in holdings where h.active { recordDynamicMeta(rawIssuer: h.institution) }
        for e in entitlements where e.deletedAt == nil { recordDynamicMeta(rawIssuer: e.issuer) }
        for o in visibleOffers {
            recordDynamicMeta(rawIssuer: o.issuer)
            let key = IssuerRegistry.canonicalKey(for: o.issuer)
            offerCountsByKey[key, default: 0] += 1
        }

        var foldedBankKeySet = Set<String>()
        func items(_ keys: [String]) -> [InstitutionSidebarItem] {
            keys.compactMap { key in
                let isOtherPay = key == WorkspacePaymentGrouping.otherPaymentPlatformKey
                let isOtherBank = key == WorkspaceBankGrouping.otherBankKey
                let displayName: String
                let domain: IssuerDomain
                if isOtherPay {
                    displayName = "其他支付平台"
                    domain = .payment
                } else if isOtherBank {
                    displayName = "其他银行"
                    domain = .bank
                } else if let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) {
                    displayName = known.canonicalName
                    domain = known.domain
                } else if let dyn = dynamicMetaByKey[key] {
                    displayName = dyn.name
                    domain = dyn.domain
                } else {
                    return nil
                }
                let count: Int
                if isOtherPay {
                    count = visibleOffers.filter { matchesInstitution($0.issuer, filterKey: key) }.count
                } else if isOtherBank {
                    count = foldedBankKeySet.reduce(0) { $0 + (offerCountsByKey[$1] ?? 0) }
                } else {
                    count = offerCountsByKey[key] ?? 0
                }
                return InstitutionSidebarItem(key: key, name: displayName, domain: domain, offerCount: count)
            }
        }

        // Only surface institutions that actually have at least one active holding, active entitlement,
        // or visible Discovery offer so the sidebar never displays empty banks or payment platforms.
        let heldBankKeys = Set(
            holdings
                .filter { $0.active && IssuerRegistry.inferDomain(for: $0.institution) == .bank }
                .map { IssuerRegistry.canonicalKey(for: $0.institution) }
        )

        func autoCollectKeys(for targetDomain: IssuerDomain) -> [String] {
            var seen = Set<String>()
            var heldOrdered: [String] = []
            for h in holdings where h.active {
                let key = IssuerRegistry.canonicalKey(for: h.institution)
                guard IssuerRegistry.inferDomain(for: h.institution) == targetDomain,
                      seen.insert(key).inserted else { continue }
                heldOrdered.append(key)
            }
            var discoveredKeys: [String] = []
            for e in entitlements where e.deletedAt == nil {
                let key = IssuerRegistry.canonicalKey(for: e.issuer)
                guard IssuerRegistry.inferDomain(for: e.issuer) == targetDomain,
                      seen.insert(key).inserted else { continue }
                discoveredKeys.append(key)
            }
            for o in visibleOffers {
                let key = IssuerRegistry.canonicalKey(for: o.issuer)
                guard IssuerRegistry.inferDomain(for: o.issuer) == targetDomain,
                      seen.insert(key).inserted else { continue }
                discoveredKeys.append(key)
            }
            discoveredKeys.sort { lhs, rhs in
                let lc = offerCountsByKey[lhs] ?? 0
                let rc = offerCountsByKey[rhs] ?? 0
                if lc != rc { return lc > rc }
                return lhs < rhs
            }
            return heldOrdered + discoveredKeys
        }

        let bankKeys: [String]
        if let overrideKeys = sidebarBankKeysOverride {
            bankKeys = overrideKeys
            foldedBankKeySet = []
        } else {
            let collectedBanks = autoCollectKeys(for: .bank)
            var standaloneBanks: [String] = []
            for key in collectedBanks {
                let count = offerCountsByKey[key] ?? 0
                if heldBankKeys.contains(key) || count >= WorkspaceBankGrouping.minStandaloneOfferCount {
                    standaloneBanks.append(key)
                } else {
                    foldedBankKeySet.insert(key)
                }
            }
            if !foldedBankKeySet.isEmpty {
                standaloneBanks.append(WorkspaceBankGrouping.otherBankKey)
            }
            bankKeys = standaloneBanks
        }
        cachedFoldedOtherBankKeys = (rev, today, foldedBankKeySet)
        let paymentKeys: [String] = isSyntheticPreview
            ? WorkspacePaymentGrouping.sidebarPaymentKeys
            : autoCollectKeys(for: .payment)
        let airlineKeys: [String] = sidebarAirlineKeysOverride ?? autoCollectKeys(for: .airline)

        var result: [InstitutionSidebarGroup] = []
        let bankItems = items(bankKeys)
        if !bankItems.isEmpty {
            result.append(InstitutionSidebarGroup(id: "banks", title: "我的银行", items: bankItems))
        }
        let paymentItems = items(paymentKeys)
        if !paymentItems.isEmpty {
            result.append(InstitutionSidebarGroup(id: "payments", title: "支付平台", items: paymentItems))
        }
        let airlineItems = items(airlineKeys)
        if !airlineItems.isEmpty {
            result.append(InstitutionSidebarGroup(id: "airlines", title: "我的航司", items: airlineItems))
        }
        cachedInstitutionGroups = (rev, today, result)
        return result
    }

    /// Protocol-required discovery query backed directly by `LocalSearchEngine` + `OfferVisibility`.
    public func discoveryOffers(
        scope: DiscoveryScope, institutionKey: String?, includeIneligible: Bool, searchQuery: String
    ) -> [OfferSummary] {
        discoveryOffers(
            scope: scope,
            institutionKey: institutionKey,
            includeIneligible: includeIneligible,
            searchQuery: searchQuery,
            issuerFilter: nil,
            categoryFilter: nil,
            favoriteOnly: false,
            fitFilter: nil,
            sortOrder: .byTime
        )
    }

    private func currentDiscoveryCacheKey() -> DiscoveryProjectionCacheKey {
        DiscoveryProjectionCacheKey(
            revision: revision,
            refDay: referenceDate,
            isCardApplyTab: activeSpace == .cardApply,
            scope: discoveryScope,
            institutionKey: selectedInstitutionKey,
            fitMode: discoveryFitMode,
            sortOrder: sortOrder,
            issuerFilters: selectedIssuerFilters,
            categoryFilters: selectedCategoryFilters
        )
    }

    /// Full 4-dimension filtered and sorted Discovery / Card-Apply query for the Mac workspace.
    public func filteredDiscoveryOffers() -> [OfferSummary] {
        let key = currentDiscoveryCacheKey()
        if let cached = cachedFilteredDiscovery[key] {
            return cached
        }
        let isCardApplyTab = key.isCardApplyTab
        var list = discoveryOffers(
            scope: isCardApplyTab ? .discovery : key.scope,
            institutionKey: key.institutionKey,
            includeIneligible: isCardApplyTab
                ? (selectedFitFilter == nil || key.fitMode == .ineligibleOnly || key.fitMode == .all)
                : (key.fitMode == .ineligibleOnly || key.fitMode == .all),
            searchQuery: "",
            issuerFilter: nil,
            categoryFilter: nil,
            favoriteOnly: false,
            fitFilter: selectedFitFilter,
            sortOrder: key.sortOrder,
            cardApplyOnly: isCardApplyTab
        )
        if !key.issuerFilters.isEmpty {
            list = list.filter { summary in
                key.issuerFilters.contains { matchesInstitution(summary.offer.issuer, filterKey: $0) }
            }
        }
        if !key.categoryFilters.isEmpty {
            list = list.filter { key.categoryFilters.contains($0.offer.category) }
        }
        if cachedFilteredDiscovery.count >= Self.maxDiscoveryCacheEntries {
            cachedFilteredDiscovery.removeAll(keepingCapacity: true)
        }
        cachedFilteredDiscovery[key] = list
        return list
    }

    /// Flat cached row model for `LazyVStack` virtualization (avoids nested `ForEach` overhead on 1,000+ offers).
    public enum DiscoveryListRowItem: Identifiable {
        case header(id: String, title: String)
        case offer(OfferSummary)

        public var id: String {
            switch self {
            case .header(let id, _): return "hdr:\(id)"
            case .offer(let summary): return summary.id
            }
        }
    }

    public func flatDiscoveryRows(isInstitutionView: Bool) -> [DiscoveryListRowItem] {
        let key = currentDiscoveryCacheKey()
        if let cached = cachedFlatDiscoveryRows[key]?[isInstitutionView] {
            return cached
        }
        let groups = groupedDiscoveryOffers()
        guard !groups.isEmpty else {
            cachedFlatDiscoveryRows[key, default: [:]][isInstitutionView] = []
            return []
        }
        var rows: [DiscoveryListRowItem] = []
        if isInstitutionView {
            let total = groups.reduce(0) { $0 + $1.items.count }
            rows.reserveCapacity(total + 1)
            rows.append(.header(id: "inst-active", title: "进行中 · \(total)"))
            for group in groups {
                for item in group.items {
                    rows.append(.offer(item))
                }
            }
        } else {
            let total = groups.reduce(0) { $0 + $1.items.count + 1 }
            rows.reserveCapacity(total)
            for group in groups {
                rows.append(.header(id: group.id, title: group.title))
                for item in group.items {
                    rows.append(.offer(item))
                }
            }
        }
        if cachedFlatDiscoveryRows.count >= Self.maxDiscoveryCacheEntries {
            cachedFlatDiscoveryRows.removeAll(keepingCapacity: true)
        }
        cachedFlatDiscoveryRows[key, default: [:]][isInstitutionView] = rows
        return rows
    }

    private func offersByIDMap() -> [String: OfferRecord] {
        let rev = revision
        if let cached = cachedOffersByID, cached.revision == rev {
            return cached.map
        }
        var map: [String: OfferRecord] = [:]
        map.reserveCapacity(offers.count)
        for offer in offers where offer.deletedAt == nil {
            map[offer.id] = offer
        }
        cachedOffersByID = (rev, map)
        return map
    }

    /// Date- or institution-grouped Discovery sections matching `feed()` in `docs/design/views.js`.
    public func groupedDiscoveryOffers() -> [DiscoveryOfferGroup] {
        let key = currentDiscoveryCacheKey()
        if let cached = cachedGroupedDiscovery[key] {
            return cached
        }
        let items = filteredDiscoveryOffers()
        guard !items.isEmpty else {
            cachedGroupedDiscovery[key] = []
            return []
        }
        var buckets: [(id: String, title: String, items: [OfferSummary])] = []
        var indexByKey: [String: Int] = [:]

        for item in items {
            let bucketKey: String
            let title: String
            if key.sortOrder == .byInstitution {
                bucketKey = item.offer.canonicalIssuer
                title = item.offer.issuer
            } else {
                let dayKey: String = {
                    if let date = ISO8601Timestamp.date(from: item.offer.publishedAt) {
                        return CalendarPlanner.civilDate(of: date, in: .current).isoString
                    }
                    return String(item.offer.publishedAt.prefix(10))
                }()
                let bucket = publishedDayBucket(dayKey)
                bucketKey = bucket.key
                title = bucket.title
            }
            if let idx = indexByKey[bucketKey] {
                buckets[idx].items.append(item)
            } else {
                indexByKey[bucketKey] = buckets.count
                buckets.append((id: bucketKey, title: title, items: [item]))
            }
        }
        let result = buckets.map { DiscoveryOfferGroup(id: $0.id, title: $0.title, items: $0.items) }
        if cachedGroupedDiscovery.count >= Self.maxDiscoveryCacheEntries {
            cachedGroupedDiscovery.removeAll(keepingCapacity: true)
        }
        cachedGroupedDiscovery[key] = result
        return result
    }

    private func publishedDayBucket(_ isoDay: String) -> (key: String, title: String) {
        let today = referenceDate
        if isoDay == today.isoString {
            let wd = chineseWeekdayLabel(today)
            return (isoDay, "今天 · \(today.month)月\(today.day)日\(wd.isEmpty ? "" : " \(wd)")")
        }
        let yesterday = today.addingDays(-1)
        if isoDay == yesterday.isoString {
            return (isoDay, "昨天 · \(yesterday.month)月\(yesterday.day)日")
        }
        if let parsed = CivilDate(isoString: isoDay) {
            let diff = calendarDayDistance(from: parsed, to: today)
            if diff >= 2 && diff <= 6 {
                return ("earlier-this-week", "本周早些时候")
            }
            return (isoDay, "\(parsed.month)月\(parsed.day)日")
        }
        return (isoDay, isoDay)
    }

    private func localGregorianCalendar() -> Calendar {
        let tz = previewZone
        if let cached = cachedLocalCalendar, cached.tzID == tz.identifier {
            return cached.cal
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        cachedLocalCalendar = (tz.identifier, cal)
        return cal
    }

    private func chineseWeekdayLabel(_ civil: CivilDate) -> String {
        guard let date = civil.date(in: previewZone.identifier, hour: 12) else { return "" }
        let wd = localGregorianCalendar().component(.weekday, from: date)
        let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return (1...7).contains(wd) ? names[wd] : ""
    }

    private func calendarDayDistance(from start: CivilDate, to end: CivilDate) -> Int {
        guard let d1 = start.date(in: previewZone.identifier, hour: 12),
              let d2 = end.date(in: previewZone.identifier, hour: 12) else { return 0 }
        return localGregorianCalendar().dateComponents([.day], from: d1, to: d2).day ?? 0
    }

    public func discoveryOffers(
        scope: DiscoveryScope,
        institutionKey: String?,
        includeIneligible: Bool,
        searchQuery: String,
        issuerFilter: String?,
        categoryFilter: OfferCategory?,
        favoriteOnly: Bool,
        fitFilter: FitStatus?,
        sortOrder: DiscoverySortOrder,
        cardApplyOnly: Bool = false
    ) -> [OfferSummary] {
        var tokens: [SearchTokenFilter] = []
        var aggregateKeys: [String] = []
        if let key = institutionKey, !key.isEmpty {
            if key == WorkspacePaymentGrouping.otherPaymentPlatformKey || key == WorkspaceBankGrouping.otherBankKey {
                aggregateKeys.append(key)
            } else {
                let name = IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName ?? key
                tokens.append(.issuer(name))
            }
        }
        if let issuerFilter, !issuerFilter.isEmpty {
            if issuerFilter == WorkspacePaymentGrouping.otherPaymentPlatformKey || issuerFilter == WorkspaceBankGrouping.otherBankKey {
                aggregateKeys.append(issuerFilter)
            } else {
                let name = IssuerRegistry.allIssuers.first(where: { $0.key == issuerFilter })?.canonicalName ?? issuerFilter
                tokens.append(.issuer(name))
            }
        }
        if let categoryFilter {
            tokens.append(.category(categoryFilter))
        }
        if favoriteOnly {
            tokens.append(.favoriteOnly)
        }
        if let fitFilter {
            tokens.append(.fitStatus(fitFilter))
        }

        let effectiveScope: OfferScope = (scope == .favorites) ? .favorites : .discovery
        let effectiveIncludeIneligible = includeIneligible || fitFilter == .ineligible || (cardApplyOnly && fitFilter == nil)

        let rawHits = searchEngine.search(
            query: searchQuery,
            tokens: tokens,
            scope: effectiveScope,
            holdings: holdings,
            catalogInitialized: userProfile.catalogInitialized,
            includeIneligible: effectiveIncludeIneligible,
            ignoredSeriesKeys: Set(userProfile.ignoredSeriesKeys),
            now: previewInstant
        )
        let scopeFilteredHits: [SearchHit] = if cardApplyOnly {
            rawHits.filter { $0.offer.isCardApplyOrNewMember }
        } else if scope == .favorites {
            rawHits
        } else {
            // Card-apply / new-member acquisition offers live strictly in the sidebar 「开卡礼」 tab, never in 「发现」.
            rawHits.filter { !$0.offer.isCardApplyOrNewMember }
        }
        let hits = aggregateKeys.isEmpty
            ? scopeFilteredHits
            : scopeFilteredHits.filter { hit in
                aggregateKeys.allSatisfy { matchesInstitution(hit.offer.issuer, filterKey: $0) }
            }

        var summaries = hits.map { hit -> OfferSummary in
            let offer = hit.offer
            let meta = catalog.offerMeta[offer.id]
            let part = activeParticipation(for: offer.id)
            return OfferSummary(
                offer: offer,
                fitStatus: hit.fitStatus ?? FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: userProfile.catalogInitialized),
                conditionSummary: meta?.conditionSummary ?? offer.path ?? "",
                deadlineDisplay: offer.deadline ?? meta?.deadlineDisplay ?? "未记录",
                isTracked: part?.trackingEnabled == true,
                openOccurrence: makeOpenOccurrence(for: offer, participation: part)
            )
        }

        if sortOrder == .byInstitution {
            summaries.sort { lhs, rhs in
                if lhs.offer.canonicalIssuer != rhs.offer.canonicalIssuer {
                    return lhs.offer.canonicalIssuer < rhs.offer.canonicalIssuer
                }
                return lhs.offer.publishedAt > rhs.offer.publishedAt
            }
        }
        return summaries
    }

    /// Lightweight O(1) toolbar summary avoiding full `OfferDetailProjection` construction (2x FitEvaluator + CalendarPlanner).
    public func offerToolbarState(
        offerId: String
    ) -> (id: String, isFavorite: Bool, hasAISummary: Bool, isTracked: Bool)? {
        guard let offer = offersByIDMap()[offerId] else { return nil }
        let part = activeParticipation(for: offerId)
        return (
            id: offer.id,
            isFavorite: offer.isFavorite,
            hasAISummary: offer.aiSummaryMarkdown != nil,
            isTracked: part?.trackingEnabled == true
        )
    }

    public func offerDetail(offerId: String) -> OfferDetailProjection? {
        let rev = revision
        let today = referenceDate
        if let cached = cachedOfferDetail,
           cached.revision == rev,
           cached.refDay == today,
           let hit = cached.entries[offerId] {
            return hit
        }
        guard let offer = offersByIDMap()[offerId] else { return nil }
        let meta = catalog.offerMeta[offer.id]
        let part = activeParticipation(for: offer.id)
        let activePersonalReminders = (part?.personalReminders ?? []).filter { $0.deletedAt == nil }
        let effectiveFit = FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: userProfile.catalogInitialized)
        var autoCopy = offer
        autoCopy.fitOverride = nil
        let automaticFit = FitEvaluator.evaluate(offer: autoCopy, holdings: holdings, catalogInitialized: userProfile.catalogInitialized)
        let audience: String = switch offer.audience {
        case .all: "所有客户"
        case .newCustomer: "仅限新客户"
        case .existingCustomer: "仅限现有客户"
        case .invited: "仅限受邀客户"
        case .unknown: "未记录"
        }
        let condition = meta?.conditionSummary ?? audience
        let deadline = offer.deadline ?? meta?.deadlineDisplay ?? "未记录"
        let quota = offer.planningRules?.periodQuota.map { quota in
            let period: String = switch quota.period {
            case .daily: "每日"
            case .weekly: "每周"
            case .monthly: "每月"
            case .quarterly: "每季"
            case .yearly: "每年"
            case .total: "累计"
            }
            return "\(period)最多 \(quota.count) 次"
        }
        let ruleFacts: [OfferRuleFact] = [
            OfferRuleFact(index: 0, label: "适用条件", value: condition),
            OfferRuleFact(index: 1, label: "活动时间", value: deadline),
            OfferRuleFact(index: 2, label: "参与方式", value: offer.path ?? offer.entries.first?.label ?? "未记录"),
            OfferRuleFact(index: 3, label: "次数与限制", value: quota ?? "未记录"),
            OfferRuleFact(index: 4, label: "奖励发放", value: "详见原文"),
        ]
        let projection = OfferDetailProjection(
            offer: offer,
            fitStatus: effectiveFit,
            automaticFitStatus: automaticFit,
            isManualFitOverride: offer.fitOverride != nil,
            matchedHoldingsSummary: meta?.matchedHoldingsSummary ?? matchedHoldingsSummary(for: offer),
            eligibilityExplanation: meta?.eligibilityExplanation ?? "根据当前已录入卡片自动判断。",
            conditionSummary: condition,
            deadlineDisplay: deadline,
            periodDisplay: meta?.periodDisplay ?? part?.periodKey ?? "当期",
            isTracked: part?.trackingEnabled == true,
            reminderLevel: part?.reminderLevel ?? .off,
            openOccurrence: makeOpenOccurrence(for: offer, participation: part),
            officialEvidence: offer.evidence.filter { $0.kind == .official },
            communityEvidence: offer.evidence.filter { $0.kind == .community },
            personalReminders: activePersonalReminders,
            ruleFacts: ruleFacts
        )
        var entries: [String: OfferDetailProjection]
        if let existing = cachedOfferDetail, existing.revision == rev, existing.refDay == today {
            entries = existing.entries.count >= 32 ? [:] : existing.entries
        } else {
            entries = [:]
        }
        entries[offerId] = projection
        cachedOfferDetail = (rev, today, entries)
        return projection
    }

    /// Protocol-required single-filter tracking query.
    public func trackedCampaigns(filter: TrackingStatusFilter) -> [TrackedCampaignRow] {
        let all = allTrackedCampaignRows(institutionKey: nil)
        guard filter != .all else { return all }
        return all.filter { $0.statusCategory == filter }
    }

    public func trackedCampaign(offerId: String) -> TrackedCampaignRow? {
        cachedAllTrackedRowsSnapshot().byOfferID[offerId]
    }

    private func cachedAllTrackedRowsSnapshot() -> (rows: [TrackedCampaignRow], byOfferID: [String: TrackedCampaignRow]) {
        let rev = revision
        let today = referenceDate
        if let cached = cachedAllTrackedRows, cached.revision == rev, cached.refDay == today {
            return (cached.rows, cached.byOfferID)
        }
        let rows = computeAllTrackedCampaignRows(institutionKey: nil, includeStopped: true)
        let byOfferID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        cachedAllTrackedRows = (rev, today, rows, byOfferID)
        return (rows, byOfferID)
    }

    func trackingSlots(for row: TrackedCampaignRow, periodKey: String?, focus: OccurrenceIdentity?) -> [TrackingSlotDetail] {
        let periods = participations.filter { $0.offerId == row.id }
        let active = row.currentParticipation
        let requested = focus.flatMap { occurrence in periods.first { $0.id == occurrence.participationID } }
            ?? periodKey.flatMap { key in
                periods.first { $0.periodKey == key && $0.subjectHoldingId == active.subjectHoldingId }
                    ?? periods.first { $0.periodKey == key }
            }
        let selected = requested ?? active
        let isTracking = selected.trackingEnabled && !CalendarPlanner.isCampaignExplicitlyStopped(row.offer)
        let now = previewInstant
        let zone = CalendarPlanner.governingTimeZone(for: row.offer)
        let today = CalendarPlanner.civilDate(of: now, in: zone)
        let bounds = CalendarPlanner.periodBounds(for: selected.periodKey)
        let planning = row.offer.planningRules
        let validity = row.offer.deadline.flatMap(CalendarPlanner.parseDeadline)
        let deadlines = [planning?.enrollmentDeadline, row.offer.deadline].compactMap { $0 }
            + (planning?.additionalEnrollmentDeadlines ?? [])
        let explicitDates = deadlines.compactMap(CalendarPlanner.parseDeadline).map { deadline in
            switch deadline {
            case .timed(let time): CalendarPlanner.civilDate(of: time, in: zone)
            case .dateOnly(let date): date
            }
        }
        let start = bounds?.start ?? min(today, explicitDates.min() ?? today)
        let end = bounds?.end ?? max(today, explicitDates.max() ?? today)
        guard let from = start.date(in: zone.identifier, hour: 0),
              let to = end.addingDays(1).date(in: zone.identifier, hour: 0) else { return [] }
        let occurrences = CalendarPlanner.trackingDetailOccurrences(
            offer: row.offer, participation: selected, participations: periods, holdings: holdings,
            profile: userProfile, from: from, to: to
        )
        let fit = FitEvaluator.evaluate(offer: row.offer, holdings: holdings, catalogInitialized: userProfile.catalogInitialized)
        let validityEnded: Bool
        switch validity {
        case .timed(let time): validityEnded = time < now
        case .dateOnly(let date): validityEnded = date < today
        case nil: validityEnded = false
        }
        return occurrences.compactMap { occurrence in
            let slotToday = CalendarPlanner.civilDate(of: now, in: TimeZone(identifier: occurrence.governingTimeZoneID) ?? zone)
            let recorded = selected.occurrenceState(for: occurrence.identity)?.status
            let skipped = recorded == .skipped || selected.enrollmentState == .skipped
            let enrolled = occurrence.effectiveState == .enrolled
            guard occurrence.localDate >= slotToday || skipped || enrolled
                    || selected.id != active.id || focus == occurrence.identity else { return nil }
            let ended = validityEnded || (occurrence.exactTime.map { $0 < now } ?? (occurrence.localDate < slotToday))
            let status: TrackingSlotDetail.State
            if enrolled { status = .enrolled }
            else if skipped { status = .skipped }
            else if !isTracking { status = .stopped }
            else if fit == .ineligible { status = .ineligible }
            else if ended { status = .expired }
            else if occurrence.effectiveState == .skipped { status = .quotaReached }
            else if occurrence.requiresVerification || (occurrence.identity.kind == .enrollmentWindow && fit == .pending) {
                status = .needsVerification
            } else if occurrence.identity.kind == .timedDrop, let time = occurrence.exactTime, time > now {
                status = .upcoming
            } else { status = .pending }
            return TrackingSlotDetail(occurrence: occurrence, state: status,
                canSkip: status == .pending || status == .upcoming || status == .needsVerification,
                canRestore: recorded == .skipped && selected.enrollmentState != .skipped && isTracking && !ended && fit != .ineligible)
        }
    }

    public func linkedEntitlements(offerId: String, periodKey: String) -> [EntitlementRecord] {
        entitlementsByLinkedOfferID()[offerId]?.filter { $0.periodKey == periodKey } ?? []
    }

    /// Multi-select phase-filtered tracking query for the Mac workspace (M7).
    /// Includes stopped campaigns that retain unsettled prior awards or appear under the `历史` filter.
    public func filteredTrackedCampaigns() -> [TrackedCampaignRow] {
        let includeHistory = selectedTrackingPhases.contains(.history)
        let all = allTrackedCampaignRows(
            institutionKey: selectedInstitutionKey,
            includeStopped: true
        )
        let visible = all.filter { row in
            if !row.isStopped && !row.isHistoryOnly { return true }
            if includeHistory { return true }
            return row.priorPeriodNote != nil
        }
        guard !selectedTrackingPhases.isEmpty else { return visible }
        return visible.filter { !$0.phases.isDisjoint(with: selectedTrackingPhases) }
    }

    private func allTrackedCampaignRows(
        institutionKey: String?,
        includeStopped: Bool = false
    ) -> [TrackedCampaignRow] {
        let all = cachedAllTrackedRowsSnapshot().rows
        if institutionKey == nil && includeStopped {
            return all
        }
        return all.filter { row in
            if !includeStopped && (row.isStopped || row.isHistoryOnly) { return false }
            if let key = institutionKey, !key.isEmpty, !matchesInstitution(row.offer.issuer, filterKey: key) {
                return false
            }
            return true
        }
    }

    private func computeAllTrackedCampaignRows(
        institutionKey: String?,
        includeStopped: Bool = false
    ) -> [TrackedCampaignRow] {
        let entitlementsByOffer = entitlementsByLinkedOfferID()
        return offers.compactMap { offer -> (OfferRecord, ParticipationRecord)? in
            guard offer.deletedAt == nil, let part = activeParticipation(for: offer.id) else { return nil }
            if !part.trackingEnabled && !includeStopped { return nil }
            if let key = institutionKey, !key.isEmpty, !matchesInstitution(offer.issuer, filterKey: key) {
                return nil
            }
            return (offer, part)
        }
        .sorted { lhs, rhs in
            let l = lhs.0.trackedAt ?? lhs.1.createdAt
            let r = rhs.0.trackedAt ?? rhs.1.createdAt
            return l != r ? l > r : lhs.0.id < rhs.0.id
        }
        .compactMap { offer, part in
            let progressSummary = BalanceCalculator.progressSummary(from: part.logs)
            let headline = progressSummary.headline
            let open = makeOpenOccurrence(for: offer, participation: part)
            let linkedEnts = entitlementsByOffer[offer.id] ?? []
            let (rawStatus, category, rawPhases) = classifyTrackingStatus(
                offer: offer,
                participation: part,
                headline: headline,
                openOccurrence: open,
                linkedEntitlements: linkedEnts.filter {
                    part.subjectHoldingId == nil || $0.periodKey == nil || $0.periodKey == part.periodKey
                }
            )
            let stopped = !part.trackingEnabled || offer.trackingState.isExplicitlyStopped
            let closed = part.subjectHoldingId != nil && (part.enrollmentState == .skipped || part.cardPeriod(for: offer, at: previewInstant) == .past)
            var phases = rawPhases
            if closed { phases.subtract([.needsEnrollment, .inProgress]) }
            if stopped || closed { phases.insert(.history) }
            let priorNote = linkedEnts.compactMap { item -> PriorPeriodInlineNote? in
                guard let key = item.periodKey, key < part.periodKey,
                      item.state == .promised || item.state == .claimable else { return nil }
                let estimatedText: String? = item.expectedPayoutDeadline.flatMap { raw -> String? in
                    guard let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
                    let civil: CivilDate = switch parsed {
                    case .dateOnly(let d): d
                    case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: previewZone)
                    }
                    return "预计 \(civil.month)月\(civil.day)日前（仅供参考）"
                }
                return PriorPeriodInlineNote(
                    periodKey: key,
                    label: item.title,
                    statusText: item.state == .promised ? "待发放" : "待领取",
                    valueDisplay: item.valueDisplay,
                    estimatedPayoutText: estimatedText,
                    isClaimable: item.state == .claimable
                )
            }.max { $0.periodKey < $1.periodKey }
            let fit = FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: userProfile.catalogInitialized)
            let baseRow = TrackedCampaignRow(
                offer: offer,
                currentParticipation: part,
                periodLabel: catalog.offerMeta[offer.id]?.periodDisplay ?? part.periodKey,
                statusText: stopped ? "已停止后续跟踪" : (closed ? "本期已结束" : rawStatus),
                statusCategory: closed && phases == [.history] ? .all : category,
                phases: phases,
                headlineProgress: headline,
                includesAutoSpendEstimate: progressSummary.includesAutoSpendEstimate,
                priorPeriodNote: catalog.priorPeriodNotes[offer.id] ?? priorNote,
                openOccurrence: stopped ? nil : open,
                isStopped: stopped,
                fitStatus: fit
            )
            let nextDropSummary = stopped
                ? nil
                : computeNextDropSummary(for: baseRow, periodKey: part.periodKey)
            return TrackedCampaignRow(
                offer: offer,
                currentParticipation: part,
                periodLabel: baseRow.periodLabel,
                statusText: baseRow.statusText,
                statusCategory: category,
                phases: phases,
                headlineProgress: headline,
                includesAutoSpendEstimate: progressSummary.includesAutoSpendEstimate,
                priorPeriodNote: baseRow.priorPeriodNote,
                openOccurrence: baseRow.openOccurrence,
                isStopped: stopped,
                fitStatus: fit,
                nextDropSummary: nextDropSummary
            )
        }
    }

    private func computeNextDropSummary(for row: TrackedCampaignRow, periodKey: String) -> String? {
        guard row.offer.planningRules?.dropSchedule != nil else { return nil }
        let slots = trackingSlots(for: row, periodKey: periodKey, focus: nil)
        guard let nextDrop = slots.first(where: { slot in
            slot.id.kind == .timedDrop && (slot.state == .upcoming || slot.state == .pending)
        }) else { return nil }
        let d = nextDrop.occurrence.localDate
        if let exact = nextDrop.occurrence.exactTime {
            let tz = TimeZone(identifier: nextDrop.occurrence.governingTimeZoneID) ?? previewZone
            var cal = localGregorianCalendar()
            if cal.timeZone.identifier != tz.identifier {
                cal.timeZone = tz
            }
            let comps = cal.dateComponents([.hour, .minute], from: exact)
            let hhmm = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
            return "下一场 \(d.month)月\(d.day)日 \(hhmm)"
        }
        return "下一场 \(d.month)月\(d.day)日"
    }

    /// Tracking space calendar events powered by real `CalendarPlanner.planCalendarEvents(..., options: .trackingWorkspace)`,
    /// honoring institution scope and active Tracking phase filter chips.
    public func calendarEvents(year: Int? = nil, month: Int? = nil) -> [CalendarEvent] {
        let y = year ?? calendarYear
        let m = month ?? calendarMonth
        let instKey = selectedInstitutionKey
        let cacheKey = CalendarEventsCacheKey(
            revision: revision,
            year: y,
            month: m,
            institutionKey: instKey,
            phases: selectedTrackingPhases
        )
        if let cached = cachedCalendarEvents, cached.key == cacheKey {
            return cached.value
        }
        let raw = CalendarPlanner.planCalendarEvents(
            offers: offers,
            participations: participations,
            entitlements: entitlements,
            holdings: holdings,
            profile: userProfile,
            year: y,
            month: m,
            localTimeZone: previewZone,
            options: .trackingWorkspace
        )
        let phaseMap: [String: Set<TrackingPhaseFilter>] = selectedTrackingPhases.isEmpty
            ? [:]
            : Dictionary(uniqueKeysWithValues: allTrackedCampaignRows(institutionKey: instKey, includeStopped: true).map { ($0.id, $0.phases) })

        let filtered = raw.filter { event in
            if let instKey, !instKey.isEmpty {
                guard let issuer = event.issuer, matchesInstitution(issuer, filterKey: instKey) else { return false }
            }
            if !selectedTrackingPhases.isEmpty {
                let offerID: String? = switch event.identity {
                case .trackedOccurrence(let occurrence): occurrence.offerID
                case .estimatedPayout(let id), .overduePayoutCheck(let id):
                    entitlements.first { $0.id == id }?.linkedOfferId
                default: nil
                }
                if let offerID {
                    return phaseMap[offerID]?.isDisjoint(with: selectedTrackingPhases) == false
                }
            }
            return true
        }
        cachedCalendarEvents = (cacheKey, filtered)
        return filtered
    }

    /// Grouped Wallet `按到期` buckets grouped by each exact local date (matching design mockup `卡包 · 按到期`).
    public func walletExpiryBuckets(institutionKey: String? = nil) -> [WalletExpiryBucket] {
        let resolvedInst = institutionKey ?? selectedInstitutionKey
        let cacheKey = WalletExpiryCacheKey(revision: revision, refDay: referenceDate, institutionKey: resolvedInst)
        if let cached = cachedWalletExpiryBuckets, cached.key == cacheKey {
            return cached.value
        }
        let rows = walletExpiryRows(institutionKey: institutionKey)
        guard !rows.isEmpty else {
            cachedWalletExpiryBuckets = (cacheKey, [])
            return []
        }
        var buckets: [(id: String, title: String, rows: [WalletExpiryRow])] = []
        var indexByKey: [String: Int] = [:]

        func appendRow(_ row: WalletExpiryRow, key: String, title: String) {
            if let idx = indexByKey[key] {
                buckets[idx].rows.append(row)
            } else {
                indexByKey[key] = buckets.count
                buckets.append((id: key, title: title, rows: [row]))
            }
        }

        for row in rows {
            if let st = row.state, [.used, .expired, .fulfilled, .credited].contains(st) {
                let label: String
                switch st {
                case .used: label = "已使用"
                case .expired: label = "已过期"
                case .fulfilled: label = "已兑现"
                case .credited: label = "已入账"
                default: label = "历史"
                }
                appendRow(row, key: "state:\(st.rawValue)", title: label)
            } else {
                let wd = chineseWeekdayLabel(row.localDate)
                let yearPrefix = row.localDate.year == referenceDate.year ? "" : "\(row.localDate.year)年"
                let title = "\(yearPrefix)\(row.localDate.month)月\(row.localDate.day)日\(wd.isEmpty ? "" : " \(wd)")"
                appendRow(row, key: "date:\(row.localDate.isoString)", title: title)
            }
        }
        let result = buckets.map { WalletExpiryBucket(id: $0.id, title: $0.title, rows: $0.rows) }
        cachedWalletExpiryBuckets = (cacheKey, result)
        return result
    }

    public func shiftCalendarMonth(by delta: Int) {
        var nextMonth = calendarMonth + delta
        var nextYear = calendarYear
        while nextMonth > 12 {
            nextMonth -= 12
            nextYear += 1
        }
        while nextMonth < 1 {
            nextMonth += 12
            nextYear -= 1
        }
        calendarYear = nextYear
        calendarMonth = nextMonth
        selectedCalendarDay = CivilDate(year: nextYear, month: nextMonth, day: 1)
    }

    public func jumpCalendarToToday() {
        calendarYear = referenceDate.year
        calendarMonth = referenceDate.month
        selectedCalendarDay = referenceDate
    }

    // MARK: - Wallet Projections (M6)

    public func walletCardGroups() -> [WalletHoldingGroup] {
        walletCardGroups(statusFilter: nil, institutionKey: nil, unwaivedAnnualFeeOnly: false)
    }

    public func filteredWalletCardGroups() -> [WalletHoldingGroup] {
        let rawBase = walletCardGroups(
            statusFilter: .current,
            institutionKey: selectedInstitutionKey,
            unwaivedAnnualFeeOnly: walletUnwaivedAnnualFeeOnly
        )
        // Dedicated `航司会籍` mode owns airline memberships in the top-level Wallet space (Decision D1).
        let base: [WalletHoldingGroup] = if selectedInstitutionKey == nil {
            rawBase.filter { group in
                guard let holding = group.holding, holding.kind != .card else { return true }
                return !isAirlineInstitution(holding.institution)
            }
        } else {
            rawBase
        }
        if walletRepaymentMode && !walletUnwaivedAnnualFeeOnly {
            let today = referenceDate
            return base
                .filter { $0.holding?.kind == .card && $0.holding?.billingCycle?.currentDueDate(asOf: today) != nil }
                .sorted { lhs, rhs in
                    let lCycle = lhs.holding?.billingCycle
                    let rCycle = rhs.holding?.billingCycle
                    let lPaid = lCycle?.isPaidForCurrentCycle(asOf: today) ?? true
                    let rPaid = rCycle?.isPaidForCurrentCycle(asOf: today) ?? true
                    if lPaid != rPaid { return !lPaid }
                    let lDue = lCycle?.currentDueDate(asOf: today)
                    let rDue = rCycle?.currentDueDate(asOf: today)
                    switch (lDue, rDue) {
                    case let (l?, r?) where l != r: return l < r
                    default: return lhs.id < rhs.id
                    }
                }
        }
        if walletIncompleteTasksOnly && !walletUnwaivedAnnualFeeOnly {
            let matched: [(index: Int, group: WalletHoldingGroup, needsEnrollment: Bool)] = base.enumerated().compactMap { idx, group in
                guard let holding = group.holding else { return nil }
                let summary = walletCardTodoSummary(for: holding.id, linkedRows: group.rows)
                guard summary.hasIncompleteTask else { return nil }
                return (idx, group, !summary.needsEnrollmentTasks.isEmpty)
            }
            return matched
                .sorted { lhs, rhs in
                    if lhs.needsEnrollment != rhs.needsEnrollment { return lhs.needsEnrollment }
                    return lhs.index < rhs.index
                }
                .map(\.group)
        }
        guard walletTodoOnly && !walletUnwaivedAnnualFeeOnly else { return base }
        return base.filter { group in
            guard let holding = group.holding else { return false }
            return walletCardTodoSummary(for: holding.id, linkedRows: group.rows).hasTodo
        }
    }

    public func configuredRepaymentCardCount(institutionKey: String? = nil) -> Int {
        let instFilter = institutionKey ?? selectedInstitutionKey
        return holdings.reduce(0) { count, holding in
            guard holding.active, holding.kind == .card,
                  holding.billingCycle?.currentDueDate(asOf: referenceDate) != nil else {
                return count
            }
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(holding.institution, filterKey: instFilter) {
                return count
            }
            return count + 1
        }
    }

    public func walletTodoCardCount(institutionKey: String? = nil) -> Int {
        let groups = walletCardGroups(
            statusFilter: .current,
            institutionKey: institutionKey ?? selectedInstitutionKey,
            unwaivedAnnualFeeOnly: false
        )
        return groups.reduce(into: 0) { count, group in
            guard let holding = group.holding else { return }
            if walletCardTodoSummary(for: holding.id, linkedRows: group.rows).hasTodo {
                count += 1
            }
        }
    }

    public func walletIncompleteTaskCardCount(institutionKey: String? = nil) -> Int {
        let groups = walletCardGroups(
            statusFilter: .current,
            institutionKey: institutionKey ?? selectedInstitutionKey,
            unwaivedAnnualFeeOnly: false
        )
        return groups.reduce(into: 0) { count, group in
            guard let holding = group.holding else { return }
            if walletCardTodoSummary(for: holding.id, linkedRows: group.rows).hasIncompleteTask {
                count += 1
            }
        }
    }

    public func taskNeedsEnrollment(_ task: TrackedCampaignRow) -> Bool {
        guard !task.isStopped, !task.phases.contains(.history) else { return false }
        if task.phases.contains(.needsEnrollment)
            || task.statusCategory == .needsEnrollment
            || task.openOccurrence?.canConfirmNow == true {
            return true
        }
        guard task.offer.planningRules?.enrollmentMode == .manual else { return false }
        let occState = task.openOccurrence?.enrollmentState
        if occState == .enrolled || occState == .skipped { return false }
        return task.currentParticipation.enrollmentState == .notEnrolled
    }

    public func isTaskSpendAchieved(_ task: TrackedCampaignRow) -> Bool {
        task.isSpendAchieved
    }

    public func taskNeedsSpend(_ task: TrackedCampaignRow) -> Bool {
        guard !task.isStopped, !task.phases.contains(.history), !isTaskSpendAchieved(task) else { return false }
        let tiers = task.offer.planningRules?.tiers ?? []
        if tiers.contains(where: { $0.threshold.minorUnits > 0 }) {
            return true
        }
        if task.headlineProgress != nil {
            return true
        }
        if task.offer.planningRules?.enrollmentMode == .manual {
            return false
        }
        return task.phases.contains(.inProgress)
            && !task.phases.contains(.claimable)
            && !task.phases.contains(.promised)
    }

    public func hasLinkedRollingPool(forOfferId offerId: String) -> Bool {
        entitlements.contains { ent in
            ent.deletedAt == nil
                && ent.family == .allowancePool
                && ent.linkedOfferId == offerId
                && ent.rewardMetadata.rollingExpiryRule != nil
        }
    }

    public static func isUpcomingTask(_ task: TrackedCampaignRow, asOf today: CivilDate) -> Bool {
        guard let bounds = CalendarPlanner.periodBounds(for: task.currentParticipation.periodKey) else {
            return false
        }
        return bounds.start > today
    }

    public func walletCardTodoSummary(
        for holdingId: String,
        linkedRows: [WalletEntitlementRow]? = nil
    ) -> WalletCardTodoSummary {
        let rows: [WalletEntitlementRow]
        if let linkedRows {
            rows = linkedRows
        } else {
            rows = walletCardGroups(statusFilter: .current, institutionKey: nil, unwaivedAnnualFeeOnly: false)
                .first(where: { $0.holding?.id == holdingId })?.rows ?? []
        }

        let today = referenceDate
        let claimableRows = rows.filter { $0.entitlement.state == .claimable }
        let now = previewInstant
        let allCardTasks = cachedAllTrackedRowsSnapshot().rows.filter { row in
            !row.isStopped && !row.offer.trackingState.isExplicitlyStopped
                && row.currentParticipation.subjectHoldingId == holdingId && row.currentParticipation.enrollmentState != .skipped
        }
        let monthlyTasks = allCardTasks.filter { $0.currentParticipation.cardPeriod(for: $0.offer, at: now) == .current }
        let upcomingTasks = allCardTasks
            .filter { $0.currentParticipation.cardPeriod(for: $0.offer, at: now) == .upcoming }
            .sorted { lhs, rhs in
                let lKey = lhs.currentParticipation.periodKey
                let rKey = rhs.currentParticipation.periodKey
                if lKey != rKey { return lKey < rKey }
                return lhs.offer.id < rhs.offer.id
            }
        let needsEnrollmentTasks = monthlyTasks.filter(taskNeedsEnrollment)
        let needsSpendTasks = monthlyTasks.filter(taskNeedsSpend)

        let expiringSoonRows = rows.filter { row in
            guard row.entitlement.state == .available else { return false }
            if let rolling = row.entitlement.earliestRollingExpiryBatch(asOf: today, timeZoneIdentifier: previewZone.identifier) {
                return rolling.daysRemaining >= 0 && rolling.daysRemaining <= 14
            }
            if let bal = row.balance, bal.minorUnits <= 0 { return false }
            guard let rawExp = row.entitlement.expiresAt,
                  let parsed = CalendarPlanner.parseDeadline(rawExp) else {
                return false
            }
            let day: CivilDate = switch parsed {
            case .dateOnly(let d): d
            case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: previewZone)
            }
            let dist = DRCalendar.dayDistance(from: today, to: day)
            return dist >= 0 && dist <= 14
        }

        let urgentRollingBatch: (quantity: ScaledQuantity, date: CivilDate, daysRemaining: Int)? = rows
            .compactMap { $0.entitlement.earliestRollingExpiryBatch(asOf: today, timeZoneIdentifier: previewZone.identifier) }
            .filter { $0.daysRemaining >= 0 && $0.daysRemaining <= 14 }
            .min { $0.date < $1.date }

        let urgentRepaymentDays: Int? = {
            guard let holding = holdings.first(where: { $0.id == holdingId && $0.active }),
                  let cycle = holding.billingCycle,
                  !cycle.isPaidForCurrentCycle(asOf: today),
                  let due = cycle.currentDueDate(asOf: today) else {
                return nil
            }
            let days = DRCalendar.dayDistance(from: today, to: due)
            return (days >= 0 && days <= 5) ? days : nil
        }()

        var incompleteBadges: [WalletCardTodoBadge] = []
        if !needsEnrollmentTasks.isEmpty {
            let label = needsEnrollmentTasks.count > 1 ? "待报名 \(needsEnrollmentTasks.count)" : "待报名"
            incompleteBadges.append(WalletCardTodoBadge(text: label, tone: .enroll))
        }
        if let spendTask = needsSpendTasks.first {
            incompleteBadges.append(Self.makeSpendBadge(for: spendTask))
        }

        var badges: [WalletCardTodoBadge] = []
        if let repayDays = urgentRepaymentDays {
            badges.append(
                WalletCardTodoBadge(
                    text: repayDays == 0 ? "今天还款" : "剩\(repayDays)天还",
                    tone: .expiring
                )
            )
        }
        if let urgentRollingBatch {
            badges.append(
                WalletCardTodoBadge(
                    text: "\(urgentRollingBatch.quantity.formattedString)将过期",
                    tone: .expiring
                )
            )
        }
        if !claimableRows.isEmpty {
            let label = claimableRows.count > 1 ? "待领 \(claimableRows.count)" : "待领取"
            badges.append(WalletCardTodoBadge(text: label, tone: .claim))
        }
        if !incompleteBadges.isEmpty {
            badges.append(contentsOf: incompleteBadges)
        } else if !monthlyTasks.isEmpty {
            badges.append(WalletCardTodoBadge(text: "本月达标", tone: .done))
        } else if !expiringSoonRows.isEmpty && badges.isEmpty {
            let label = expiringSoonRows.count > 1 ? "\(expiringSoonRows.count)项将清零" : "即将清零"
            badges.append(WalletCardTodoBadge(text: label, tone: .expiring))
        }

        return WalletCardTodoSummary(
            claimableRows: claimableRows,
            monthlyTasks: monthlyTasks,
            upcomingTasks: upcomingTasks,
            needsEnrollmentTasks: needsEnrollmentTasks,
            needsSpendTasks: needsSpendTasks,
            expiringSoonRows: expiringSoonRows,
            badges: badges,
            incompleteBadges: incompleteBadges
        )
    }

    private static func makeSpendBadge(for task: TrackedCampaignRow) -> WalletCardTodoBadge {
        let tiers = task.offer.planningRules?.tiers ?? []
        let highestTarget = tiers.map(\.threshold).max(by: { $0.minorUnits < $1.minorUnits })
        let currentVal = task.headlineProgress?.value
        let isMonthly = task.offer.planningRules?.usesMonthlySpendLabels ?? true
        let spendPrefix = isMonthly ? "月刷" : "刷"
        if let target = highestTarget, target.minorUnits > 0,
           let cur = currentVal, cur.unit == target.unit {
            let pct = Int(min(99, (Double(cur.minorUnits) / Double(target.minorUnits)) * 100.0).rounded())
            if pct > 0 {
                return WalletCardTodoBadge(text: "刷 \(pct)%", tone: .spend)
            }
            return WalletCardTodoBadge(text: "\(spendPrefix) \(compactSpendTarget(target))", tone: .spend)
        }
        if let target = highestTarget, target.minorUnits > 0 {
            return WalletCardTodoBadge(text: "\(spendPrefix) \(compactSpendTarget(target))", tone: .spend)
        }
        if let cur = currentVal, cur.minorUnits > 0 {
            return WalletCardTodoBadge(text: "已刷 \(compactSpendTarget(cur))", tone: .spend)
        }
        return WalletCardTodoBadge(text: isMonthly ? "月刷任务" : "刷卡任务", tone: .spend)
    }

    private static func compactSpendTarget(_ qty: ScaledQuantity) -> String {
        let val = Double(qty.minorUnits) / Double(ScaledQuantity.scaleFactor)
        switch qty.unit {
        case .cny:
            if val >= 10_000, val.truncatingRemainder(dividingBy: 10_000) == 0 {
                return "¥\(Int(val / 10_000))万"
            }
            return "¥\(Int(val.rounded()).formatted(.number.grouping(.automatic)))"
        case .usd:
            return "$\(Int(val.rounded()).formatted(.number.grouping(.automatic)))"
        case .hkd:
            return "HK$\(Int(val.rounded()).formatted(.number.grouping(.automatic)))"
        case .count:
            return "\(Int(val.rounded()))笔"
        default:
            return "\(Int(val.rounded()))"
        }
    }

    public func filteredBenefitGroups() -> [BenefitIssuerGroup] {
        benefitGroups(
            statusFilter: selectedWalletStatus,
            institutionKey: selectedInstitutionKey
        )
    }

    public func benefitStatusCount(_ status: WalletStatusFilter, institutionKey: String? = nil) -> Int {
        let resolvedInst = institutionKey ?? selectedInstitutionKey
        let verifiedAirlineKeys = CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: entitlements)
        return entitlements.reduce(into: 0) { count, raw in
            guard raw.family != .pointsMilesAccount else { return }
            guard !CalendarPlanner.isSupersededSMSMileageExpiry(raw, verifiedAirlineKeys: verifiedAirlineKeys) else { return }
            let ent = effectiveWalletEntitlement(raw)
            guard status.matches(ent.state) else { return }
            if let resolvedInst, !resolvedInst.isEmpty,
               !matchesInstitution(ent.issuer, filterKey: resolvedInst) {
                return
            }
            count += 1
        }
    }

    public func benefitGroups(
        statusFilter: WalletStatusFilter?,
        institutionKey: String?
    ) -> [BenefitIssuerGroup] {
        let cacheKey = BenefitGroupsCacheKey(
            revision: revision,
            refDay: referenceDate,
            statusFilter: statusFilter,
            institutionKey: institutionKey
        )
        if let cached = cachedBenefitIssuerGroups, cached.key == cacheKey {
            return cached.value
        }
        let verifiedAirlineKeys = CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: entitlements)
        let filteredEntitlements = entitlements.compactMap { raw -> EntitlementRecord? in
            guard raw.family != .pointsMilesAccount else { return nil }
            guard !CalendarPlanner.isSupersededSMSMileageExpiry(raw, verifiedAirlineKeys: verifiedAirlineKeys) else { return nil }
            let ent = effectiveWalletEntitlement(raw)
            if let statusFilter, !statusFilter.matches(ent.state) { return nil }
            if let instKey = institutionKey, !instKey.isEmpty,
               !matchesInstitution(ent.issuer, filterKey: instKey) {
                return nil
            }
            return ent
        }

        func stateRank(_ state: EntitlementState) -> Int {
            switch state {
            case .claimable: 0
            case .available: 1
            case .promised: 2
            case .used: 3
            case .expired: 4
            case .fulfilled: 5
            case .credited: 6
            }
        }

        var buckets: [String: (issuerKey: String?, title: String, subtitle: String, items: [EntitlementRecord])] = [:]
        for ent in filteredEntitlements {
            let trimmed = ent.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
            let bucketId: String
            let issuerKey: String?
            let title: String
            let subtitle: String
            if trimmed.isEmpty {
                bucketId = "benefit:other"
                issuerKey = nil
                title = "其他权益"
                subtitle = "未归属特定机构"
            } else {
                let key = IssuerRegistry.canonicalKey(for: trimmed)
                bucketId = "benefit:\(key)"
                issuerKey = key
                title = IssuerRegistry.canonicalName(for: trimmed)
                subtitle = switch IssuerRegistry.inferDomain(for: trimmed) {
                case .bank: "银行"
                case .payment: "支付平台"
                case .airline: "航司"
                case .cardNetwork: "卡组织"
                case .merchant, .none: "商户 / 机构"
                }
            }
            if var existing = buckets[bucketId] {
                existing.items.append(ent)
                buckets[bucketId] = existing
            } else {
                buckets[bucketId] = (issuerKey, title, subtitle, [ent])
            }
        }

        let unsortedGroups: [BenefitIssuerGroup] = buckets.map { element in
            let bucketId = element.key
            let bucket = element.value
            let sortedItems = bucket.items.sorted { (lhs: EntitlementRecord, rhs: EntitlementRecord) -> Bool in
                let lr = stateRank(lhs.state)
                let rr = stateRank(rhs.state)
                if lr != rr { return lr < rr }
                switch (lhs.expiresAt, rhs.expiresAt) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                    return lhs.id < rhs.id
                }
            }
            let rows = sortedItems.map { ent in
                makeWalletRow(for: ent, contextHoldingId: ent.linkedHoldingIds.first)
            }
            return BenefitIssuerGroup(
                id: bucketId,
                issuerKey: bucket.issuerKey,
                title: bucket.title,
                subtitle: bucket.subtitle,
                rows: rows
            )
        }
        let groups = unsortedGroups.sorted { lhs, rhs in
            let lhsOther = lhs.issuerKey == nil
            let rhsOther = rhs.issuerKey == nil
            if lhsOther != rhsOther { return !lhsOther }
            if lhs.rows.count != rhs.rows.count { return lhs.rows.count > rhs.rows.count }
            return lhs.title.localizedCompare(rhs.title) == .orderedAscending
        }

        cachedBenefitIssuerGroups = (cacheKey, groups)
        return groups
    }

    public func unwaivedAnnualFeeCardCount(institutionKey: String? = nil) -> Int {
        let instFilter = institutionKey ?? selectedInstitutionKey
        return holdings.reduce(0) { count, holding in
            guard holding.active, holding.kind == .card,
                  let fee = holding.annualFee,
                  fee.policy == .charged,
                  !fee.isWaivedForCurrentCycle(asOf: referenceDate) else {
                return count
            }
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(holding.institution, filterKey: instFilter) {
                return count
            }
            return count + 1
        }
    }

    private func effectiveWalletEntitlement(_ item: EntitlementRecord) -> EntitlementRecord {
        if item.usesRollingBatches && item.rewardMetadata.rollingExpiryRule != nil {
            return item
        }
        // `.promised` awaits `expectedPayoutDeadline` (overdue payouts remain `.promised` for check alerts).
        guard item.state == .available || item.state == .claimable,
              let rawExpiry = item.expiresAt,
              let parsed = CalendarPlanner.parseDeadline(rawExpiry) else {
            return item
        }
        let expiryDay: CivilDate
        switch parsed {
        case .dateOnly(let d): expiryDay = d
        case .timed(let dt): expiryDay = CalendarPlanner.civilDate(of: dt, in: previewZone)
        }
        guard expiryDay < referenceDate else { return item }
        var copy = item
        copy.state = .expired
        return copy
    }

    public func walletCardGroups(
        statusFilter: WalletStatusFilter?,
        institutionKey: String?,
        unwaivedAnnualFeeOnly: Bool = false
    ) -> [WalletHoldingGroup] {
        let cacheKey = WalletGroupsCacheKey(
            revision: revision,
            refDay: referenceDate,
            statusFilter: statusFilter,
            institutionKey: institutionKey,
            unwaivedAnnualFeeOnly: unwaivedAnnualFeeOnly
        )
        if let cached = cachedWalletCardGroups, cached.key == cacheKey {
            return cached.value
        }
        let filteredEntitlements = entitlements.map(effectiveWalletEntitlement).filter { ent in
            if let statusFilter, !statusFilter.matches(ent.state) { return false }
            if let instKey = institutionKey, !instKey.isEmpty,
               !matchesInstitution(ent.issuer, filterKey: instKey) {
                return false
            }
            return true
        }

        let visibleHoldings = holdings.filter { holding in
            guard holding.active && (holding.kind == .card || holding.kind == .account || holding.kind == .membership) else { return false }
            if let instKey = institutionKey, !instKey.isEmpty,
               !matchesInstitution(holding.institution, filterKey: instKey) {
                return false
            }
            if unwaivedAnnualFeeOnly {
                guard holding.kind == .card,
                      let fee = holding.annualFee,
                      fee.policy == .charged,
                      !fee.isWaivedForCurrentCycle(asOf: referenceDate) else {
                    return false
                }
            }
            return true
        }
        // When filtering by unwaived annual fee, sort by soonest upcoming billing date first (undated after).
        // Otherwise prioritize held cards before accounts/memberships so primary bank cards lead the Wallet list.
        let orderedHoldings: [HoldingRecord]
        if unwaivedAnnualFeeOnly {
            let today = referenceDate
            orderedHoldings = visibleHoldings.sorted { lhs, rhs in
                let lhsDue = lhs.annualFee?.nextBillingDate(asOf: today)
                let rhsDue = rhs.annualFee?.nextBillingDate(asOf: today)
                switch (lhsDue, rhsDue) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    if lhs.canonicalInstitution != rhs.canonicalInstitution {
                        return lhs.canonicalInstitution < rhs.canonicalInstitution
                    }
                    return lhs.name < rhs.name
                }
            }
        } else {
            orderedHoldings = visibleHoldings.filter { $0.kind == .card }
                + visibleHoldings.filter { $0.kind != .card }
        }

        // Pre-bucket explicitly linked entitlements by linkedHoldingId.
        // Wallet card list stays 100% pure (actual holdings & their linked perks only);
        // unlinked vouchers / claimable rights live in the dedicated `权益券` (`.benefits`) space.
        var entitlementsByHoldingID: [String: [EntitlementRecord]] = [:]
        for ent in filteredEntitlements {
            let linkedIDs = ent.linkedHoldingIds
            guard !linkedIDs.isEmpty else { continue }
            for hid in linkedIDs {
                entitlementsByHoldingID[hid, default: []].append(ent)
            }
        }

        let groups = orderedHoldings.map { holding in
            let linked = entitlementsByHoldingID[holding.id] ?? []
            let holdingRows = linked.map { makeWalletRow(for: $0, contextHoldingId: holding.id) }
            return WalletHoldingGroup(
                id: holding.id,
                holding: holding,
                title: walletHoldingTitle(holding, linkedEntitlements: linked),
                subtitle: walletHoldingSubtitle(holding, linkedEntitlements: linked),
                rows: holdingRows
            )
        }
        cachedWalletCardGroups = (cacheKey, groups)
        return groups
    }

    private func walletHoldingTitle(_ holding: HoldingRecord, linkedEntitlements: [EntitlementRecord] = []) -> String {
        if holding.kind != .card,
           let tier = linkedEntitlements
            .first(where: { $0.family == .pointsMilesAccount })?
            .airlineMetadata.eliteTier?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !tier.isEmpty,
           !holding.name.contains(tier) {
            return "\(holding.name) \(tier)"
        }
        if let last4 = holding.last4, !last4.isEmpty {
            return "\(holding.name) ··\(last4)"
        }
        return holding.name
    }

    private func walletHoldingSubtitle(_ holding: HoldingRecord, linkedEntitlements: [EntitlementRecord]) -> String {
        let canonicalIssuer = IssuerRegistry.canonicalName(for: holding.institution)
        if let milesEnt = linkedEntitlements.first(where: { $0.family == .pointsMilesAccount }),
           let refreshed = milesEnt.airlineMetadata.lastRefreshedAt,
           let date = ISO8601Timestamp.date(from: refreshed) {
            let civil = CalendarPlanner.civilDate(of: date, in: previewZone)
            let cal = localGregorianCalendar()
            let comps = cal.dateComponents([.hour, .minute], from: date)
            let hhmm = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
            let dayPart = civil == referenceDate ? "今天 \(hhmm)" : "\(civil.month)月\(civil.day)日 \(hhmm)"
            return "\(canonicalIssuer) · 官方刷新 \(dayPart)"
        }
        let networkDisplay: String? = holding.network.map { net in
            switch net {
            case .unionpay: return "银联"
            case .visa: return "Visa"
            case .mastercard: return "Mastercard"
            case .amex: return "Amex"
            case .jcb: return "JCB"
            }
        }
        let regionDisplay: String? = holding.region.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased() != "cn" else { return nil }
            return trimmed
        }
        let tierDisplay: String? = holding.tier.map { tier in
            switch tier {
            case .classic: return "普卡"
            case .gold: return "金卡"
            case .platinum: return "白金卡"
            case .infinite: return "无限 / 钻石"
            }
        }
        return [canonicalIssuer, networkDisplay, tierDisplay, regionDisplay]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Wallet `按到期` view combining strictly dated non-airline entitlements + verified split airline validity events.
    /// Always shows current active/pending upcoming items regardless of the hidden `按卡片 / 账户` status filter.
    public func walletExpiryRows(institutionKey: String? = nil) -> [WalletExpiryRow] {
        let instFilter = institutionKey ?? selectedInstitutionKey

        var rows: [WalletExpiryRow] = []

        // 1. Strictly dated active/pending non-airline entitlements (including per-batch rolling expiry pools)
        let verifiedAirlineKeys = CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: entitlements)
        for rawEnt in entitlements where rawEnt.family != .pointsMilesAccount {
            guard !CalendarPlanner.isSupersededSMSMileageExpiry(rawEnt, verifiedAirlineKeys: verifiedAirlineKeys) else { continue }
            let ent = effectiveWalletEntitlement(rawEnt)
            guard WalletStatusFilter.current.matches(ent.state) else { continue }
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(ent.issuer, filterKey: instFilter) {
                continue
            }
            if ent.usesRollingBatches {
                let resolved = ent.resolvedRollingBatches(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier)
                var byDate: [CivilDate: (minorUnits: Int64, isPendingOnly: Bool)] = [:]
                for batch in resolved.active {
                    guard batch.quantity.minorUnits > 0, let exp = batch.expiresAt, exp >= referenceDate else { continue }
                    let cur = byDate[exp] ?? (0, false)
                    byDate[exp] = (cur.minorUnits + batch.quantity.minorUnits, false)
                }
                for batch in resolved.pending {
                    guard batch.quantity.minorUnits > 0, let exp = batch.expiresAt, exp >= referenceDate else { continue }
                    if let cur = byDate[exp] {
                        byDate[exp] = (cur.minorUnits + batch.quantity.minorUnits, cur.isPendingOnly)
                    } else {
                        byDate[exp] = (batch.quantity.minorUnits, true)
                    }
                }
                for expDate in byDate.keys.sorted() {
                    guard let entry = byDate[expDate], entry.minorUnits > 0 else { continue }
                    let qty = ScaledQuantity(minorUnits: entry.minorUnits, unit: resolved.unit)
                    let titleSuffix = entry.isPendingOnly ? "（待到账批次）" : "（滚动批次）"
                    rows.append(
                        WalletExpiryRow(
                            id: "ent-batch:\(ent.id):\(expDate.isoString)",
                            entitlementID: ent.id,
                            issuer: ent.issuer,
                            title: "\(ent.title)\(titleSuffix)",
                            detail: qty.formattedString,
                            localDate: expDate,
                            state: entry.isPendingOnly ? .promised : ent.state,
                            isMuted: ent.muted,
                            source: .entitlement(ent)
                        )
                    )
                }
                continue
            }
            let rawDate = ent.state == .promised ? ent.expectedPayoutDeadline : ent.expiresAt
            guard let rawDate, let parsed = CalendarPlanner.parseDeadline(rawDate) else { continue }
            let civil: CivilDate
            switch parsed {
            case .dateOnly(let d): civil = d
            case .timed(let dt): civil = CalendarPlanner.civilDate(of: dt, in: previewZone)
            }
            let balance = ent.family == .voucherInstance ? nil : BalanceCalculator.remainingBalance(from: ent.logs)
            if let balance, balance.minorUnits <= 0 { continue }
            let detail = balance?.formattedString ?? ent.valueDisplay
            rows.append(
                WalletExpiryRow(
                    id: "ent:\(ent.id)",
                    entitlementID: ent.id,
                    issuer: ent.issuer,
                    title: ent.title,
                    detail: detail,
                    localDate: civil,
                    state: ent.state,
                    isMuted: ent.muted,
                    source: .entitlement(ent)
                )
            )
        }

        // 2. Split verified airline validity events via real `CalendarPlanner.planAirlineValidityEvents`
        let airlineEvents = CalendarPlanner.planAirlineValidityEvents(
            entitlements: entitlements,
            localTimeZone: previewZone,
            asOf: previewInstant
        )
        for air in airlineEvents {
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(air.issuer, filterKey: instFilter) {
                continue
            }
            rows.append(
                WalletExpiryRow(
                    id: air.identity.stableID,
                    entitlementID: air.entitlementID,
                    issuer: air.issuer,
                    title: air.title,
                    detail: air.detailSummary,
                    localDate: air.localDate,
                    state: .available,
                    isMuted: air.isMuted,
                    source: .airlineValidity(air)
                )
            )
        }

        // 3. Unwaived card annual fee billing dates (auto-rolled forward by year)
        for feeEvent in CalendarPlanner.activeCardAnnualFeeEvents(holdings: holdings, asOf: referenceDate) {
            let holding = feeEvent.holding
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(holding.institution, filterKey: instFilter) {
                continue
            }
            let cardTitle = "\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "") · 年费收取"
            rows.append(
                WalletExpiryRow(
                    id: "annual_fee:\(holding.id):\(feeEvent.billingDate.isoString)",
                    entitlementID: holding.id,
                    issuer: holding.institution,
                    title: cardTitle,
                    detail: feeEvent.annualFee.formattedAmount,
                    localDate: feeEvent.billingDate,
                    state: nil,
                    isMuted: feeEvent.annualFee.reminderMuted,
                    source: .cardAnnualFee(holding, feeEvent.billingDate)
                )
            )
        }

        // 4. Unpaid monthly card repayment due dates
        for repayEvent in CalendarPlanner.activeCardRepaymentEvents(holdings: holdings, asOf: referenceDate) {
            let holding = repayEvent.holding
            if let instFilter, !instFilter.isEmpty, !matchesInstitution(holding.institution, filterKey: instFilter) {
                continue
            }
            let cardTitle = "\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "") · 账单还款"
            let detail = repayEvent.billingCycle.autoRepayEnabled ? "自动还款" : "待还"
            rows.append(
                WalletExpiryRow(
                    id: "repayment:\(holding.id):\(repayEvent.dueDate.isoString)",
                    entitlementID: holding.id,
                    issuer: holding.institution,
                    title: cardTitle,
                    detail: detail,
                    localDate: repayEvent.dueDate,
                    state: nil,
                    isMuted: repayEvent.billingCycle.reminderMuted,
                    source: .cardRepayment(holding, repayEvent.dueDate)
                )
            )
        }

        return rows.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Travel Benefits Lookup (Lounge & Transfer)

    public func travelLookupIssuers(kind: TravelBenefitKind? = nil) -> [(key: String, name: String)] {
        let targetKind = kind ?? travelLookupKind
        var seen = Set<String>()
        var result: [(key: String, name: String)] = []
        for program in travelPrograms where program.kind == targetKind {
            let key = IssuerRegistry.canonicalKey(for: program.issuer)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append((key: key, name: IssuerRegistry.canonicalName(for: program.issuer)))
        }
        return result.sorted { $0.name < $1.name }
    }

    public func travelBalanceBadges(for program: TravelProgramRecord) -> [String] {
        let linked = travelLinkedEntitlements(for: program)
        var badges: [String] = []
        for ent in linked {
            let effective = effectiveWalletEntitlement(ent)
            guard WalletStatusFilter.current.matches(effective.state) else { continue }
            if effective.family == .allowancePool, let rem = BalanceCalculator.remainingBalance(from: effective.logs) {
                badges.append("剩 \(rem.formattedString)")
            } else {
                let val = effective.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    let prefix = effective.state == .claimable ? "待领 " : (effective.state == .promised ? "待发 " : "可用 ")
                    badges.append("\(prefix)\(val)")
                }
            }
        }
        return Array(badges.prefix(2))
    }

    public func travelLinkedHoldings(for program: TravelProgramRecord) -> [HoldingRecord] {
        let ids = Set(program.linkedHoldingIds)
        guard !ids.isEmpty else { return [] }
        return holdings.filter { $0.active && ids.contains($0.id) }
    }

    public func travelLinkedEntitlements(for program: TravelProgramRecord) -> [EntitlementRecord] {
        let ids = Set(program.linkedEntitlementIds)
        guard !ids.isEmpty else { return [] }
        return entitlements.filter { $0.deletedAt == nil && ids.contains($0.id) }
    }

    public func candidateEntitlementsForTravelProgram(issuer: String) -> [EntitlementRecord] {
        let targetKey = IssuerRegistry.canonicalKey(for: issuer)
        return entitlements
            .map(effectiveWalletEntitlement)
            .filter { ent in
                guard ent.deletedAt == nil, WalletStatusFilter.current.matches(ent.state) else { return false }
                guard ent.family != .pointsMilesAccount else { return false }
                return targetKey.isEmpty || IssuerRegistry.canonicalKey(for: ent.issuer) == targetKey
            }
    }

    public func candidateHoldingsForTravelProgram(issuer: String) -> [HoldingRecord] {
        let targetKey = IssuerRegistry.canonicalKey(for: issuer)
        return holdings.filter { holding in
            guard holding.active, holding.kind == .card else { return false }
            return targetKey.isEmpty || IssuerRegistry.canonicalKey(for: holding.institution) == targetKey
        }
    }

    public func filteredTravelLookupGroups(
        kind: TravelBenefitKind? = nil,
        query: String? = nil,
        issuerKey: String? = nil,
        stationKind: TravelStationKind? = nil
    ) -> [TravelStationLookupGroup] {
        let activeKind = kind ?? travelLookupKind
        let rawQuery = (query ?? travelLookupQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        let activeIssuer = issuerKey ?? travelLookupIssuerKey ?? selectedInstitutionKey
        let activeStationKind = stationKind ?? travelLookupStationKind

        let programsById = Dictionary(
            uniqueKeysWithValues: travelPrograms
                .filter { $0.kind == activeKind }
                .map { ($0.id, $0) }
        )
        let queryTokens = rawQuery
            .lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·,，、/|")))
            .filter { !$0.isEmpty }

        var matchedRows: [TravelLookupMatchRow] = []

        switch activeKind {
        case .transfer:
            for entry in travelTransfers {
                guard let program = programsById[entry.programId] else { continue }
                if let activeIssuer, !activeIssuer.isEmpty, !matchesInstitution(program.issuer, filterKey: activeIssuer) {
                    continue
                }
                if let activeStationKind, entry.stationKind != activeStationKind {
                    continue
                }
                if !queryTokens.isEmpty {
                    let haystack = [
                        entry.countryRegion,
                        entry.city,
                        entry.stationName,
                        entry.stationCode ?? "",
                        entry.stationKind.title,
                        entry.supportedAreas.joined(separator: " "),
                        entry.excludedAreas.joined(separator: " "),
                        entry.notes ?? "",
                        entry.surchargeNote ?? "",
                        program.issuer,
                        program.canonicalIssuer,
                        program.programName,
                        program.provider ?? "",
                    ].joined(separator: " ").lowercased()
                    guard queryTokens.allSatisfy({ haystack.contains($0) }) else { continue }
                }
                matchedRows.append(TravelLookupMatchRow(
                    id: "transfer::\(entry.id)",
                    program: program,
                    payload: .transfer(entry),
                    balanceBadges: travelBalanceBadges(for: program)
                ))
            }

        case .lounge:
            for entry in travelLounges {
                guard let program = programsById[entry.programId] else { continue }
                if let activeIssuer, !activeIssuer.isEmpty, !matchesInstitution(program.issuer, filterKey: activeIssuer) {
                    continue
                }
                if let activeStationKind, entry.stationKind != activeStationKind {
                    continue
                }
                if !queryTokens.isEmpty {
                    let haystack = [
                        entry.countryRegion,
                        entry.city,
                        entry.stationName,
                        entry.stationCode ?? "",
                        entry.stationKind.title,
                        entry.terminal ?? "",
                        entry.loungeName,
                        entry.locationDetail ?? "",
                        entry.securityArea.title,
                        entry.domesticOrInternational ?? "",
                        entry.features.joined(separator: " "),
                        entry.guestRule ?? "",
                        entry.notes ?? "",
                        program.issuer,
                        program.canonicalIssuer,
                        program.programName,
                        program.provider ?? "",
                    ].joined(separator: " ").lowercased()
                    guard queryTokens.allSatisfy({ haystack.contains($0) }) else { continue }
                }
                matchedRows.append(TravelLookupMatchRow(
                    id: "lounge::\(entry.id)",
                    program: program,
                    payload: .lounge(entry),
                    balanceBadges: travelBalanceBadges(for: program)
                ))
            }
        }

        // Group reverse-lookup results by (city, stationName, stationKind)
        var groupOrder: [String] = []
        var byKey: [String: (country: String, city: String, station: String, code: String?, kind: TravelStationKind, rows: [TravelLookupMatchRow])] = [:]

        for row in matchedRows {
            let groupKey = "\(row.city.lowercased())|\(row.stationName.lowercased())|\(row.stationKind.rawValue)"
            if byKey[groupKey] == nil {
                groupOrder.append(groupKey)
                byKey[groupKey] = (row.countryRegion, row.city, row.stationName, row.stationCode, row.stationKind, [row])
            } else {
                byKey[groupKey]?.rows.append(row)
                if byKey[groupKey]?.code == nil, let c = row.stationCode {
                    byKey[groupKey]?.code = c
                }
            }
        }

        return groupOrder.compactMap { key in
            guard let item = byKey[key] else { return nil }
            let sortedRows = item.rows.sorted { lhs, rhs in
                // Prioritize rows with available wallet balance, then issuer/name
                if lhs.balanceBadges.isEmpty != rhs.balanceBadges.isEmpty {
                    return !lhs.balanceBadges.isEmpty
                }
                if lhs.program.canonicalIssuer != rhs.program.canonicalIssuer {
                    return lhs.program.canonicalIssuer < rhs.program.canonicalIssuer
                }
                return lhs.id < rhs.id
            }
            return TravelStationLookupGroup(
                id: key,
                countryRegion: item.country,
                city: item.city,
                stationName: item.station,
                stationCode: item.code,
                stationKind: item.kind,
                rows: sortedRows
            )
        }
    }

    public func travelLookupRow(id: String) -> TravelLookupMatchRow? {
        if id.hasPrefix("transfer::") {
            let rawId = String(id.dropFirst("transfer::".count))
            guard let entry = travelTransfers.first(where: { $0.id == rawId }),
                  let program = travelPrograms.first(where: { $0.id == entry.programId }) else { return nil }
            return TravelLookupMatchRow(
                id: id,
                program: program,
                payload: .transfer(entry),
                balanceBadges: travelBalanceBadges(for: program)
            )
        }
        if id.hasPrefix("lounge::") {
            let rawId = String(id.dropFirst("lounge::".count))
            guard let entry = travelLounges.first(where: { $0.id == rawId }),
                  let program = travelPrograms.first(where: { $0.id == entry.programId }) else { return nil }
            return TravelLookupMatchRow(
                id: id,
                program: program,
                payload: .lounge(entry),
                balanceBadges: travelBalanceBadges(for: program)
            )
        }
        return nil
    }

    public func findMatchingTravelProgram(
        kind: TravelBenefitKind,
        issuer: String,
        programName: String
    ) -> TravelProgramRecord? {
        try? travelRepo.findMatchingProgram(kind: kind, issuer: issuer, programName: programName)
    }

    public func parseTravelBenefit(
        kind: TravelBenefitKind,
        source: TravelBenefitDocumentParser.InputSource,
        issuerHint: String?
    ) async -> TravelBenefitParseDraft {
        let transport = runtime?.activeAITransport
        return await Task.detached(priority: .userInitiated) {
            await TravelBenefitDocumentParser.parse(
                kind: kind,
                source: source,
                issuerHint: issuerHint,
                aiTransport: transport
            )
        }.value
    }

    @discardableResult
    public func importTravelBenefit(
        kind: TravelBenefitKind,
        issuer: String,
        programName: String,
        provider: String?,
        linkedHoldingIds: [String],
        linkedEntitlementIds: [String],
        rules: TravelProgramRules,
        sourceFilename: String?,
        lounges: [TravelLoungeDraft],
        transfers: [TravelTransferDraft],
        mode: TravelImportMode
    ) throws -> TravelImportOutcome {
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIssuer.isEmpty, !trimmedName.isEmpty else {
            throw WorkspaceWriteError.invalidQuantity("请填写银行/机构与权益渠道名称。")
        }
        let now = nextTimestamp()
        let program = TravelProgramRecord(
            kind: kind,
            issuer: trimmedIssuer,
            programName: trimmedName,
            provider: provider,
            linkedHoldingIds: linkedHoldingIds,
            linkedEntitlementIds: linkedEntitlementIds,
            rules: rules,
            sourceFilename: sourceFilename,
            createdAt: now,
            updatedAt: now
        )
        let loungeRecords = lounges.map { $0.toRecord(programId: program.id, now: now) }
        let transferRecords = transfers.map { $0.toRecord(programId: program.id, now: now) }
        let outcome = try travelRepo.importProgram(
            program: program,
            loungeEntries: loungeRecords,
            transferEntries: transferRecords,
            mode: mode,
            now: now
        )
        reload()
        travelLookupKind = kind
        walletDisplayMode = .travelLookup
        if let firstRow = filteredTravelLookupGroups(kind: kind).first?.rows.first {
            selectedTravelEntryId = firstRow.id
        }
        activeToast = WorkspaceToast(
            message: "已导入「\(outcome.program.canonicalIssuer) · \(outcome.program.programName)」共 \(outcome.totalCount) 条\(kind.title)记录"
        )
        return outcome
    }

    public func updateTravelProgramLinks(
        programId: String,
        holdingIds: [String],
        entitlementIds: [String]
    ) throws {
        _ = try travelRepo.updateProgramLinks(
            programId: programId,
            holdingIds: holdingIds,
            entitlementIds: entitlementIds,
            now: nextTimestamp()
        )
        reload()
        activeToast = WorkspaceToast(message: "已更新卡片与权益关联")
    }

    public func deleteTravelProgram(id: String) throws {
        let name = travelPrograms.first(where: { $0.id == id })?.programName ?? "规则渠道"
        try travelRepo.deleteProgram(id: id)
        if let selected = selectedTravelEntryId, travelLookupRow(id: selected)?.program.id == id {
            selectedTravelEntryId = nil
        }
        reload()
        activeToast = WorkspaceToast(message: "已删除「\(name)」")
    }

    public func airlineAccounts(forInstitutionKey key: String? = nil) -> [AirlineAccountProjection] {
        let rev = revision
        let today = referenceDate
        if let cached = cachedAirlineAccounts, cached.revision == rev, cached.refDay == today, cached.key == key {
            return cached.value
        }
        let allEvents = CalendarPlanner.planAirlineValidityEvents(
            entitlements: entitlements,
            localTimeZone: previewZone,
            asOf: previewInstant
        )
        let result = entitlements
            .filter { ent in
                guard ent.family == .pointsMilesAccount, ent.deletedAt == nil else { return false }
                if let key, !key.isEmpty {
                    return IssuerRegistry.canonicalKey(for: ent.issuer) == key
                }
                return true
            }
            .map { ent in
                let linkedIDSet = Set(ent.linkedHoldingIds)
                let holding = holdings.first { linkedIDSet.contains($0.id) }
                let balance = BalanceCalculator.remainingBalance(from: ent.logs) ?? ScaledQuantity(minorUnits: 0, unit: .miles)
                let events = allEvents
                    .filter { $0.entitlementID == ent.id }
                    .sorted { lhs, rhs in
                        if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
                        return lhs.kind.rawValue < rhs.kind.rawValue
                    }
                return AirlineAccountProjection(
                    entitlement: ent,
                    holding: holding,
                    redeemableBalance: balance,
                    validityEvents: events
                )
            }
        cachedAirlineAccounts = (rev, today, key, result)
        return result
    }

    public func walletSummaryMetrics() -> WalletSummaryMetrics {
        let today = referenceDate
        return WalletSummaryMetrics(
            deduplicatedPoolPoints: BalanceCalculator.deduplicatedTotalBalance(
                for: entitlements.filter { $0.family == .allowancePool }, unit: .points, asOf: today
            ),
            availableVoucherCount: entitlements.filter { $0.family == .voucherInstance && $0.state == .available }.count,
            redeemableMiles: BalanceCalculator.deduplicatedTotalBalance(
                for: entitlements.filter { $0.family == .pointsMilesAccount }, unit: .miles, asOf: today
            ),
            linkedCardCount: holdings.filter { $0.active && ($0.kind == .card || $0.kind == .account) }.count
        )
    }

    public func seriesDisplayName(for key: String) -> String {
        let rev = revision
        let map: [String: String]
        if let cached = cachedSeriesDisplayNames, cached.revision == rev {
            map = cached.map
        } else {
            var built: [String: String] = [:]
            for offer in offers where offer.deletedAt == nil {
                let sKey = offer.effectiveSeriesKey
                if built[sKey] == nil {
                    built[sKey] = "\(offer.canonicalIssuer) · \(offer.title)"
                }
            }
            for offer in trashedOffers {
                let sKey = offer.effectiveSeriesKey
                if built[sKey] == nil {
                    built[sKey] = "\(offer.canonicalIssuer) · \(offer.title)"
                }
            }
            cachedSeriesDisplayNames = (rev, built)
            map = built
        }
        if let matched = map[key] {
            return matched
        }
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let issuerName = IssuerRegistry.canonicalName(for: parts[0])
            let slug = parts[1].replacingOccurrences(of: "-", with: " ")
            return issuerName.isEmpty ? slug : "\(issuerName) · \(slug)"
        }
        return key
    }

    public func entitlementDetail(entitlementId: String, contextHoldingId: String?) -> EntitlementDetailProjection? {
        let rev = revision
        let today = referenceDate
        let cacheKey = "\(entitlementId)|\(contextHoldingId ?? "")"
        if let cached = cachedEntitlementDetail,
           cached.revision == rev,
           cached.refDay == today,
           let hit = cached.entries[cacheKey] {
            return hit
        }
        guard let raw = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else { return nil }
        let item = effectiveWalletEntitlement(raw)
        let linkedIDSet = Set(item.linkedHoldingIds)
        let itemLogs = item.logs
        let projection = EntitlementDetailProjection(
            entitlement: item,
            contextHoldingId: contextHoldingId,
            linkedHoldings: linkedIDSet.isEmpty ? [] : holdings.filter { linkedIDSet.contains($0.id) },
            remainingBalance: item.family == .voucherInstance ? nil : item.effectivePoolBalance(asOf: today, timeZoneIdentifier: previewZone.identifier),
            activeLogs: itemLogs.filter { $0.deletedAt == nil }.sorted { EntitlementLogEntry.chronological($1, $0) },
            linkedOfferTitle: item.linkedOfferId.flatMap { offersByIDMap()[$0]?.title }
        )
        var entries: [String: EntitlementDetailProjection]
        if let existing = cachedEntitlementDetail, existing.revision == rev, existing.refDay == today {
            entries = existing.entries.count >= 32 ? [:] : existing.entries
        } else {
            entries = [:]
        }
        entries[cacheKey] = projection
        cachedEntitlementDetail = (rev, today, entries)
        return projection
    }

    // MARK: - Pending Projections (M2 — 3 Counted Sections + 4th Non-Counted Active Progress)

    public func pendingReceipts() -> [SyntheticPendingReceipt] {
        var poolReceipts: [SyntheticPendingReceipt] = []
        var campaignReceipts: [SyntheticPendingReceipt] = []

        func project(_ item: PendingFactItem, source: SourceRecord, target: ReceiptTargetKind) -> SyntheticPendingReceipt {
            let meta = catalog.receiptMeta[item.id]
            let defaultHeadline: String
            switch target {
            case .sharedPoolBalanceCheckpoint:
                defaultHeadline = "待核对余额回执 · 需指定归属"
            case .sharedPoolUsage:
                let subject = item.fact.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                defaultHeadline = subject.isEmpty ? "使用回执 · 需指定归属" : "\(subject)使用回执 · 需指定归属"
            case .campaignCandidates:
                defaultHeadline = "报名或进度回执 · 需指定归属"
            }
            return SyntheticPendingReceipt(
                pendingFact: item,
                headline: meta?.headline ?? defaultHeadline,
                rawExcerpt: source.rawText,
                receivedDisplay: meta?.receivedDisplay ?? String(item.createdAt.prefix(10)),
                targetKind: target
            )
        }

        for source in pendingSources {
            for item in source.pendingFacts {
                if item.isAmbiguousEntitlementPoolReceipt {
                    guard let amount = item.fact.amount, let unit = item.fact.unit else { continue }
                    let quantity = ScaledQuantity(double: abs(amount), unit: unit)
                    let target: ReceiptTargetKind = item.fact.category == .balanceCheckpoint
                        ? .sharedPoolBalanceCheckpoint(balance: quantity)
                        : .sharedPoolUsage(quantity: quantity)
                    poolReceipts.append(project(item, source: source, target: target))
                } else if !item.candidateOfferIds.isEmpty || !item.candidateEntitlementIds.isEmpty {
                    campaignReceipts.append(project(item, source: source, target: .campaignCandidates(offerIds: item.candidateOfferIds)))
                }
            }
        }
        return poolReceipts + campaignReceipts
    }

    public func pendingProjection() -> PendingProjection {
        let rev = revision
        let today = referenceDate
        if let cached = cachedPendingProjection, cached.revision == rev, cached.refDay == today {
            return cached.value
        }
        let summary = PendingActionPlanner.plan(
            offers: offers, participations: participations, entitlements: entitlements,
            sourcesWithPendingFacts: pendingSources, holdings: holdings, profile: userProfile,
            now: previewInstant, localTimeZone: previewZone
        )
        var deadlines: [PreviewPendingItem] = [], expiries: [PreviewPendingItem] = []
        for item in summary.items {
            let day = "\(item.localDate.month)/\(item.localDate.day)"
            let daysRemaining = calendarDayDistance(from: referenceDate, to: item.localDate)
            switch item.identity {
            case .trackedOccurrence(let slot):
                let offer = offersByIDMap()[slot.offerID]
                let issuer = offer?.issuer ?? ""
                let cleanTitle = stripIssuerPrefix(item.title, issuer: issuer)
                let part = participations.first(where: { $0.offerId == slot.offerID && $0.periodKey == slot.periodKey })
                    ?? activeParticipation(for: slot.offerID)
                let eventSuffix: String = switch slot.kind {
                case .enrollmentWindow: "报名截止"
                case .timedDrop: item.exactTime != nil ? "开抢" : "可参与场次"
                case .campaignDeadline: "达标截止"
                case .personalReminder: "个人提醒"
                }
                let displayTitle = cleanTitle.contains(eventSuffix) ? cleanTitle : "\(cleanTitle) · \(eventSuffix)"
                let displaySubtitle: String = {
                    switch slot.kind {
                    case .enrollmentWindow:
                        if part?.enrollmentState == .enrolled {
                            return "已确认报名"
                        }
                        return "尚未记录报名"
                    case .timedDrop:
                        if let level = part?.reminderLevel, level == .mustGrab {
                            return "必抢提醒 · 提前 10 分钟"
                        }
                        if let level = part?.reminderLevel, level == .normal {
                            return "规则提醒 · 已开启"
                        }
                        return item.detail
                    case .campaignDeadline, .personalReminder:
                        return item.detail
                    }
                }()
                let dueDisplay: String = {
                    if let exact = item.exactTime {
                        let cal = localGregorianCalendar()
                        let c = cal.dateComponents([.hour, .minute], from: exact)
                        return String(format: "%@ %02d:%02d", day, c.hour ?? 0, c.minute ?? 0)
                    }
                    return day
                }()
                deadlines.append(PreviewPendingItem(
                    eventIdentity: item.identity,
                    kind: .trackedDeadline(offerId: slot.offerID),
                    issuer: issuer,
                    title: displayTitle,
                    subtitle: displaySubtitle,
                    dueDisplay: dueDisplay,
                    isUrgent: daysRemaining <= 2
                ))
            case .walletExpiry, .rollingBatchExpiry:
                let entId = item.identity.targetRecordID
                let ent = entitlements.first(where: { $0.id == entId })
                let issuer = ent?.issuer ?? ""
                let cleanTitle = stripIssuerPrefix(item.title, issuer: issuer)
                let isRollingBatch: Bool = {
                    if case .rollingBatchExpiry = item.identity { return true }
                    return false
                }()
                let valueDisplay = ent?.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let titleWithValue = (!isRollingBatch && !valueDisplay.isEmpty && !cleanTitle.contains(valueDisplay))
                    ? "\(cleanTitle) \(valueDisplay)"
                    : cleanTitle
                let holdingSubtitle: String = {
                    if let firstHoldingId = ent?.linkedHoldingIds.first,
                       let holding = holdings.first(where: { $0.id == firstHoldingId }) {
                        return walletHoldingTitle(holding)
                    }
                    return item.detail == "卡包权益即将到期" ? (issuer.isEmpty ? "独立权益" : IssuerRegistry.canonicalName(for: issuer)) : item.detail
                }()
                let dueDisplay = daysRemaining >= 0 ? "\(day) · \(daysRemaining) 天" : day
                expiries.append(PreviewPendingItem(
                    eventIdentity: item.identity,
                    kind: .expiringEntitlement(entitlementId: entId),
                    issuer: issuer,
                    title: titleWithValue,
                    subtitle: holdingSubtitle,
                    dueDisplay: dueDisplay,
                    isUrgent: daysRemaining <= 7
                ))
            case .airlineValidity(let air):
                let ent = entitlements.first(where: { $0.id == air.entitlementID })
                let issuer = ent?.issuer ?? ""
                let cleanTitle = stripIssuerPrefix(item.title, issuer: issuer)
                let dueDisplay = daysRemaining >= 0 ? "\(day) · \(daysRemaining) 天" : day
                expiries.append(PreviewPendingItem(
                    eventIdentity: item.identity,
                    kind: .airlineValidity(air),
                    issuer: issuer,
                    title: cleanTitle,
                    subtitle: item.detail,
                    dueDisplay: dueDisplay,
                    isUrgent: daysRemaining <= 7
                ))
            case .cardAnnualFee(let holdingID, let billingDate):
                let holding = holdings.first(where: { $0.id == holdingID })
                let issuer = holding?.institution ?? ""
                let cleanTitle = stripIssuerPrefix(item.title, issuer: issuer)
                let dueDisplay = daysRemaining >= 0 ? "\(day) · \(daysRemaining) 天" : day
                expiries.append(PreviewPendingItem(
                    eventIdentity: item.identity,
                    kind: .cardAnnualFee(holdingId: holdingID, billingDate: billingDate),
                    issuer: issuer,
                    title: cleanTitle,
                    subtitle: item.detail,
                    dueDisplay: dueDisplay,
                    isUrgent: daysRemaining <= 7
                ))
            case .cardRepayment(let holdingID, let dueDate):
                let holding = holdings.first(where: { $0.id == holdingID })
                let issuer = holding?.institution ?? ""
                let cleanTitle = stripIssuerPrefix(item.title, issuer: issuer)
                let dueDisplay = daysRemaining >= 0 ? "\(day) · \(daysRemaining) 天" : day
                expiries.append(PreviewPendingItem(
                    eventIdentity: item.identity,
                    kind: .cardRepayment(holdingId: holdingID, dueDate: dueDate),
                    issuer: issuer,
                    title: cleanTitle,
                    subtitle: item.detail,
                    dueDisplay: dueDisplay,
                    isUrgent: daysRemaining <= 3
                ))
            case .pendingFactConfirmation, .overduePayoutCheck, .activeProgress, .estimatedPayout:
                continue
            }
        }
        let projection = PendingProjection(
            badgeCount: summary.badgeCount,
            receipts: pendingReceipts(),
            deadlineItems: deadlines,
            expiryItems: expiries,
            progressItems: summary.items(in: .activeProgress)
        )
        cachedPendingProjection = (rev, today, projection)
        return projection
    }

    private func stripIssuerPrefix(_ title: String, issuer: String) -> String {
        guard !issuer.isEmpty else { return title }
        for candidate in [issuer, IssuerRegistry.canonicalName(for: issuer)] where !candidate.isEmpty {
            let prefix = "\(candidate) · "
            if title.hasPrefix(prefix) {
                return String(title.dropFirst(prefix.count))
            }
        }
        return title
    }

    func pendingProgressRoute(for identity: ActionEventIdentity) -> ParticipationRecord? {
        guard case .activeProgress(let id) = identity else { return nil }
        return participations.first { $0.id == id }
    }

    func pendingProgressDisplayInfo(for item: PendingActionItem) -> (title: String, ratio: Double, deadlineText: String, detailText: String) {
        guard let part = pendingProgressRoute(for: item.identity),
              let offer = offers.first(where: { $0.id == part.offerId }) else {
            return (item.title, 0.0, "\(item.localDate.month)/\(item.localDate.day)", item.detail)
        }
        let cleanTitle = stripIssuerPrefix(item.title, issuer: offer.issuer)
        let headline = BalanceCalculator.headlineProgressSnapshot(from: part.logs)
        let currentQty = headline?.value
        let currentMinor = currentQty?.minorUnits ?? 0
        let matchingTiers = (offer.planningRules?.tiers ?? [])
            .filter { tier in currentQty == nil || tier.threshold.unit == currentQty?.unit }
            .sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        let targetTier = matchingTiers.first(where: { $0.threshold.minorUnits > currentMinor }) ?? matchingTiers.last
        let ratio: Double = {
            if let target = targetTier?.threshold.minorUnits, target > 0 {
                return min(1.0, max(0.0, Double(currentMinor) / Double(target)))
            }
            return currentMinor > 0 ? 0.5 : 0.0
        }()
        let deadlineDate: CivilDate = {
            if let raw = offer.deadline, let parsed = CalendarPlanner.parseDeadline(raw) {
                switch parsed {
                case .dateOnly(let d): return d
                case .timed(let dt): return CalendarPlanner.civilDate(of: dt, in: previewZone)
                }
            }
            return item.localDate
        }()
        let detailText: String = {
            if let currentQty, let target = targetTier?.threshold {
                return "\(formattedGroupedQuantity(currentQty)) / \(formattedGroupedQuantity(target))"
            }
            if let headline {
                let cutoffSuffix = headline.cutoffDate.map { " · 截至 \($0.month)月\($0.day)日" } ?? ""
                if let qty = headline.value {
                    return "已累计 \(formattedGroupedQuantity(qty))\(cutoffSuffix)"
                }
                return "\(headline.label)\(cutoffSuffix)"
            }
            return item.detail
        }()
        let deadlineStr = deadlineDate.year == referenceDate.year
            ? "\(deadlineDate.month)/\(deadlineDate.day)"
            : "\(deadlineDate.year)/\(deadlineDate.month)/\(deadlineDate.day)"
        return (cleanTitle, ratio, "截至 \(deadlineStr)", detailText)
    }

    public var pendingProgressItems: [PendingActionItem] {
        pendingProjection().progressItems
    }

    public var pendingBadgeCount: Int {
        pendingProjection().badgeCount
    }

    // MARK: - Consumed Message Log (SMS vs WeChat Separated) & Error-Case Tagging

    public func consumedSources(
        channel: ConsumedSourceChannel? = nil,
        outcome: SourceConsumptionOutcome? = nil,
        flaggedOnly: Bool? = nil
    ) -> [ConsumedSourceSummary] {
        _ = revision
        let targetChannel = channel ?? consumedChannel
        let targetOutcome = outcome ?? consumedOutcomeFilter
        let targetFlagged = flaggedOnly ?? consumedFlaggedOnly
        return (try? sourceRepo.fetchConsumedSources(
            channel: targetChannel,
            outcome: targetOutcome,
            flaggedOnly: targetFlagged
        )) ?? []
    }

    public func consumedSourcesAsync(
        channel: ConsumedSourceChannel? = nil,
        outcome: SourceConsumptionOutcome? = nil,
        flaggedOnly: Bool? = nil,
        limit: Int = 200
    ) async -> [ConsumedSourceSummary] {
        let targetChannel = channel ?? consumedChannel
        let targetOutcome = outcome ?? consumedOutcomeFilter
        let targetFlagged = flaggedOnly ?? consumedFlaggedOnly
        let repo = self.sourceRepo
        return await Task.detached(priority: .userInitiated) {
            (try? repo.fetchConsumedSources(
                channel: targetChannel,
                outcome: targetOutcome,
                flaggedOnly: targetFlagged,
                limit: limit
            )) ?? []
        }.value
    }

    public func exportFlaggedErrorCasesJSONLAsync(channel: ConsumedSourceChannel? = nil) async -> String {
        let repo = self.sourceRepo
        return await Task.detached(priority: .userInitiated) {
            (try? repo.exportFlaggedErrorCasesJSONL(channel: channel)) ?? ""
        }.value
    }

    public func consumedChannelCounts() -> (sms: Int, wechat: Int) {
        _ = revision
        return (sourceHealthStats.smsCount, sourceHealthStats.wechatCount)
    }

    public func flaggedErrorCounts() -> (total: Int, sms: Int, wechat: Int) {
        _ = revision
        let sms = sourceHealthStats.smsFlaggedCount
        let wechat = sourceHealthStats.wechatFlaggedCount
        return (sms + wechat, sms, wechat)
    }

    @discardableResult
    public func flagSourceError(
        id: String,
        category: SourceErrorCategory,
        note: String?
    ) throws -> TargetedUndoToken {
        let existing = try sourceRepo.fetchSource(id: id)
        let hadFlag = existing?.errorFlag ?? false
        let prevCategory = existing?.errorCategory
        let prevNote = existing?.errorNote
        _ = try sourceRepo.flagSourceError(id: id, category: category, note: note, now: nextTimestamp())
        cachedSourceRecordsByID.removeValue(forKey: id)
        sourcesStateVersion += 1
        scheduleAsyncStatsRefresh()
        let token = TargetedUndoToken(kind: .sourceErrorFlag(
            sourceId: id,
            hadFlag: hadFlag,
            previousCategory: prevCategory,
            previousNote: prevNote
        ))
        activeToast = WorkspaceToast(message: "已标记为错例（可用于导出 JSONL）", undoToken: token)
        return token
    }

    public func showToast(_ message: String, openURL: URL? = nil) {
        activeToast = WorkspaceToast(message: message, openURL: openURL)
    }

    @discardableResult
    public func clearSourceError(id: String) throws -> TargetedUndoToken {
        let existing = try sourceRepo.fetchSource(id: id)
        let hadFlag = existing?.errorFlag ?? false
        let prevCategory = existing?.errorCategory
        let prevNote = existing?.errorNote
        _ = try sourceRepo.clearSourceError(id: id, now: nextTimestamp())
        cachedSourceRecordsByID.removeValue(forKey: id)
        sourcesStateVersion += 1
        scheduleAsyncStatsRefresh()
        let token = TargetedUndoToken(kind: .sourceErrorFlag(
            sourceId: id,
            hadFlag: hadFlag,
            previousCategory: prevCategory,
            previousNote: prevNote
        ))
        activeToast = WorkspaceToast(message: "已取消错例标记", undoToken: token)
        return token
    }

    public func exportFlaggedErrorCasesJSONL(channel: ConsumedSourceChannel? = nil) -> String {
        (try? sourceRepo.exportFlaggedErrorCasesJSONL(channel: channel)) ?? ""
    }

    // MARK: - Write API (Real DealRadarCore Commands)

    @discardableResult
    public func toggleFavorite(offerId: String) -> TargetedUndoToken? {
        guard let offer = offersByIDMap()[offerId],
              let updated = try? offerRepo.setFavorite(offerId: offerId, isFavorite: !offer.isFavorite, now: nextTimestamp()) else {
            return nil
        }
        applyUpdatedOffer(updated, favoriteOnly: true)
        let token = TargetedUndoToken(kind: .favoriteToggle(offerId: offerId, previousValue: offer.isFavorite))
        activeToast = WorkspaceToast(message: updated.isFavorite ? "已加入收藏" : "已取消收藏", undoToken: token)
        return token
    }

    @discardableResult
    public func toggleTracking(offerId: String) -> TargetedUndoToken? {
        guard let offer = offersByIDMap()[offerId] else { return nil }
        let existing = activeParticipation(for: offerId)
        let periodKey = existing?.periodKey ?? catalog.offerMeta[offerId]?.periodKey ?? currentPeriodKey
        let holdingId = existing?.subjectHoldingId ?? matchedHoldingId(for: offer)
        let prevEnabled = existing?.trackingEnabled ?? false
        let prevReminder = existing?.reminderLevel ?? .off
        let now = nextTimestamp()

        do {
            if prevEnabled {
                try walletRepo.stopTracking(offerId: offerId, now: now)
            } else {
                try walletRepo.enableTrackingAndReminders(
                    offerId: offerId, periodKey: periodKey, subjectHoldingId: holdingId, reminderLevel: .off, now: now
                )
            }
        } catch { return nil }

        reloadTrackingMutation(affectedOfferId: offerId)
        let token = TargetedUndoToken(kind: .trackingToggle(
            offerId: offerId, periodKey: periodKey, subjectHoldingId: holdingId,
            existedBefore: existing != nil, previousTrackingEnabled: prevEnabled, previousReminderLevel: prevReminder
        ))
        activeToast = WorkspaceToast(
            message: prevEnabled ? "已停止跟踪" : "已加入跟踪 · 提醒关",
            undoToken: token,
            secondaryAction: prevEnabled ? nil : .openReminder(offerId: offerId)
        )
        return token
    }

    @discardableResult
    public func confirmOpenOccurrence(identity: OccurrenceIdentity) throws -> TargetedUndoToken {
        guard let base = participations.first(where: { $0.id == identity.participationID }) else {
            throw WorkspaceWriteError.staleState("当前活动未处于跟踪状态，请先加入跟踪。")
        }
        do {
            try walletRepo.changeOccurrence(identity, to: .enrolled, basedOn: base, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "本期报名状态已变更，请刷新后核对。")
        }

        reloadTrackingMutation(affectedOfferId: identity.offerID)
        let token = TargetedUndoToken(kind: .occurrenceConfirmation(identity: identity, previousEnrollmentState: base.enrollmentState))
        let label = catalog.offerMeta[identity.offerID]?.periodDisplay ?? identity.periodKey
        activeToast = WorkspaceToast(message: "已记录「\(label)」报名", undoToken: token)
        return token
    }

    public func confirmTaskEnrollment(for task: TrackedCampaignRow) throws {
        if let occ = task.openOccurrence, occ.canConfirmNow {
            _ = try confirmOpenOccurrence(identity: occ.identity)
            return
        }
        let part = task.currentParticipation
        do {
            _ = try walletRepo.confirmEnrollment(
                offerId: task.id,
                periodKey: part.periodKey,
                subjectHoldingId: part.subjectHoldingId,
                state: .enrolled,
                now: nextTimestamp()
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "本期报名状态已变更，请刷新后核对。")
        }
        reloadTrackingMutation(affectedOfferId: task.id)
        activeToast = WorkspaceToast(message: "已记录「\(task.periodLabel)」报名")
    }

    public func skipOccurrence(identity: OccurrenceIdentity) throws {
        try setOccurrenceSkipped(true, identity: identity)
    }

    func restoreSkippedOccurrence(identity: OccurrenceIdentity) throws {
        try setOccurrenceSkipped(false, identity: identity)
    }

    private func setOccurrenceSkipped(_ skip: Bool, identity: OccurrenceIdentity) throws {
        guard let base = participations.first(where: { $0.id == identity.participationID }) else {
            throw WorkspaceWriteError.staleState("当前活动未处于跟踪状态。")
        }
        if !skip, base.occurrenceState(for: identity)?.status != .skipped {
            throw WorkspaceWriteError.staleState("此场次已不处于跳过状态。")
        }
        do {
            try walletRepo.changeOccurrence(identity, to: skip ? .skipped : .notEnrolled, basedOn: base, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "场次状态可能已变更，请刷新后重试。")
        }
        reloadTrackingMutation(affectedOfferId: identity.offerID)
        activeToast = WorkspaceToast(message: skip ? "已跳过本场" : "已恢复本场")
    }

    public func recordProgress(
        offerId: String,
        label: String,
        value: ScaledQuantity?,
        cutoffDate: CivilDate?,
        progressKind: DealRadarCore.ProgressKind = .total,
        clearManualAchievements: Bool = false,
        editingParticipationID: String? = nil
    ) throws {
        guard let offer = offersByIDMap()[offerId] else { throw WorkspaceWriteError.recordNotFound("未找到对应活动。") }
        let instant = previewInstant
        let today = CalendarPlanner.civilDate(of: instant, in: CalendarPlanner.governingTimeZone(for: offer))
        if offer.planningRules?.resetsSpendMonthly == true,
           activeParticipation(for: offerId)?.cardPeriod(for: offer, at: instant) != .current {
            reload()
        }
        guard let part = activeParticipation(for: offerId), part.trackingEnabled else {
            throw WorkspaceWriteError.staleState("请先将活动加入跟踪再记录进度。")
        }
        let now = nextTimestamp()
        let cutoff = cutoffDate ?? (part.subjectHoldingId == nil ? referenceDate : today)
        if let editingParticipationID, editingParticipationID != part.id {
            throw WorkspaceWriteError.staleState("跟踪周期已切换，请重新打开进度窗口。")
        }
        if part.subjectHoldingId != nil {
            guard part.cardPeriod(for: offer, at: instant) == .current, part.enrollmentState != .skipped else {
                throw WorkspaceWriteError.staleState("当前没有进行中的刷卡周期，不能修改其他月份的进度。")
            }
            if let bounds = CalendarPlanner.periodBounds(for: part.periodKey),
               cutoff < bounds.start || cutoff > bounds.end || cutoff > today {
                throw WorkspaceWriteError.invalidQuantity("截至日期须在当前跟踪周期内，且不能晚于今天。")
            }
        }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLabel = progressKind == .achieved ? "已达标" : "手动记录进度"
        let snapshot = ProgressSnapshot(
            label: trimmedLabel.isEmpty ? defaultLabel : trimmedLabel,
            value: value,
            progressKind: progressKind,
            cutoffDate: cutoff,
            origin: .manualMac,
            createdAt: now
        )
        let outcome: (participation: ParticipationRecord, updatedEntitlements: [EntitlementRecord], clearedAchievementIds: [String])
        do {
            outcome = try walletRepo.recordManualProgressWithRewards(
                snapshot,
                basedOn: part,
                asOf: referenceDate,
                clearManualAchievements: clearManualAchievements,
                now: now
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "保存进度失败，请刷新后重试。")
        }

        let expectedBatchID = WalletRepository.rollingSpendBatchID(
            offerId: offerId,
            periodKey: part.periodKey,
            subjectHoldingId: part.subjectHoldingId
        )
        var syncedPoolSummary: String?
        for pool in outcome.updatedEntitlements {
            applyUpdatedEntitlement(pool)
            guard let batch = pool.buckets.first(where: { $0.batchID == expectedBatchID }),
                  let grant = batch.availableFrom, let expiry = batch.expiresAt else { continue }
            syncedPoolSummary = "预计 \(batch.quantity.formattedString)（\(grant.month)月\(grant.day)日到账 · \(expiry.month)月\(expiry.day)日到期）"
        }

        reloadTrackingMutation(affectedOfferId: offerId)
        let periodShort: String = {
            let parts = part.periodKey.split(separator: "-")
            if parts.count == 2, let m = Int(parts[1]) { return "\(m)月" }
            return ""
        }()
        let token = TargetedUndoToken(kind: .manualProgress(
            participationId: part.id,
            snapshotId: snapshot.id,
            clearedAchievementIds: outcome.clearedAchievementIds
        ))
        let valueText = value.map(formattedGroupedQuantity) ?? label
        let toastText: String = {
            if let syncedPoolSummary {
                return "已记录 \(periodShort)进度 \(valueText) · \(syncedPoolSummary)"
            }
            if progressKind == .achieved {
                return value != nil
                    ? "已标记 \(periodShort)达标 · \(valueText)"
                    : "已标记 \(periodShort)达标"
            }
            return "已记录 \(periodShort)进度 \(valueText) · 截至 \(cutoff.month)月\(cutoff.day)日"
        }()
        activeToast = WorkspaceToast(
            message: toastText,
            undoToken: token
        )
    }

    public func setManualSpendTarget(
        offerId: String,
        target: ScaledQuantity?,
        autoTrackSpendProgress: Bool? = nil,
        showToastMessage: Bool = true
    ) throws {
        guard let base = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let existingTiers = base.planningRules?.tiers ?? []
        guard existingTiers.count <= 1 && existingTiers.first?.rewardQuantity == nil else {
            throw WorkspaceWriteError.invalidQuantity("该活动已有多档官方规则，请保留原档位设置。")
        }
        let now = nextTimestamp()
        var rules = base.planningRules ?? OfferPlanningRules()
        if let target, target.minorUnits > 0 {
            let existingReward = existingTiers.first?.reward.trimmingCharacters(in: .whitespacesAndNewlines)
            let rewardLabel = (existingReward?.isEmpty == false) ? existingReward! : "自设达标目标"
            rules.tiers = [SpendTier(threshold: target, reward: rewardLabel, highestOnly: true)]
            if let autoTrackSpendProgress {
                rules.autoTrackSpendProgress = autoTrackSpendProgress
            } else if existingTiers.isEmpty && rules.autoTrackSpendProgress == nil {
                // Adding a personal target to a previously tier-less task should not silently enable auto-spend.
                rules.autoTrackSpendProgress = false
            }
        } else {
            rules.tiers = nil
            if let autoTrackSpendProgress {
                rules.autoTrackSpendProgress = autoTrackSpendProgress
            }
        }

        let updatedOffer: OfferRecord
        do {
            updatedOffer = try offerRepo.updateOfferFields(
                offerId: offerId,
                patch: OfferFieldPatch(planningRules: .some(rules)),
                basedOn: base,
                now: now
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "更新达标目标失败，请刷新后重试。")
        }
        applyUpdatedOffer(updatedOffer)

        let autoEnabledNow = (rules.tiers?.isEmpty == false) && rules.isAutoSpendProgressEnabled
        let wasAutoEnabled = !existingTiers.isEmpty && (base.planningRules?.isAutoSpendProgressEnabled ?? true)
        if !autoEnabledNow && wasAutoEnabled {
            if let part = activeParticipation(for: offerId) {
                let cleared = try walletRepo.clearAutoSpendProgressSnapshots(
                    participationId: part.id,
                    asOf: referenceDate,
                    now: now
                )
                for ent in cleared.updatedEntitlements {
                    applyUpdatedEntitlement(ent)
                }
            }
            reloadTrackingMutation(affectedOfferId: offerId)
        } else if autoEnabledNow && !wasAutoEnabled {
            let synced = (try? CardSpendProgressNoticeParser.rescanStoredBankNotices(
                sourceRepository: sourceRepo,
                walletRepository: walletRepo,
                filterOfferIds: [offerId],
                referenceDate: referenceDate,
                now: now
            )) ?? []
            if synced.contains(where: { !$0.updatedRollingEntitlementIds.isEmpty }) {
                reload()
                scheduleNotificationReconcile()
            } else {
                reloadTrackingMutation(affectedOfferId: offerId)
            }
        } else {
            reloadTrackingMutation(affectedOfferId: offerId)
        }

        if showToastMessage {
            if let target, target.minorUnits > 0 {
                activeToast = WorkspaceToast(message: "已设置达标目标 \(formattedGroupedQuantity(target))")
            } else {
                activeToast = WorkspaceToast(message: "已清除达标目标")
            }
        }
    }

    func setMonthlySpendReset(_ enabled: Bool, for row: TrackedCampaignRow) throws {
        guard let current = trackedCampaign(offerId: row.id), current.canSetMonthlySpendReset,
              current.currentParticipation.id == row.currentParticipation.id,
              var rules = current.offer.planningRules else {
            throw WorkspaceWriteError.staleState("跟踪周期已变化，请刷新后重试。")
        }
        rules.resetsSpendMonthly = enabled
        try updateOfferFields(offerId: row.id, patch: .init(planningRules: .some(rules)))
        reload()
        showToast(enabled ? "有效期内每月单独累计消费" : "已关闭每月重算，保留已有进度")
    }

    public func setAutoSpendProgressEnabled(offerId: String, enabled: Bool) throws {
        guard let base = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let now = nextTimestamp()
        var rules = base.planningRules ?? OfferPlanningRules()
        rules.autoTrackSpendProgress = enabled
        let updatedOffer: OfferRecord
        do {
            updatedOffer = try offerRepo.updateOfferFields(
                offerId: offerId,
                patch: OfferFieldPatch(planningRules: .some(rules)),
                basedOn: base,
                now: now
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "更新自动累计设置失败，请刷新后重试。")
        }
        applyUpdatedOffer(updatedOffer)

        if !enabled {
            if let part = activeParticipation(for: offerId) {
                let cleared = try walletRepo.clearAutoSpendProgressSnapshots(
                    participationId: part.id,
                    asOf: referenceDate,
                    now: now
                )
                for ent in cleared.updatedEntitlements {
                    applyUpdatedEntitlement(ent)
                }
            }
            reloadTrackingMutation(affectedOfferId: offerId)
            activeToast = WorkspaceToast(message: "已关闭该任务消费推送自动累加")
        } else {
            let synced = (try? CardSpendProgressNoticeParser.rescanStoredBankNotices(
                sourceRepository: sourceRepo,
                walletRepository: walletRepo,
                filterOfferIds: [offerId],
                referenceDate: referenceDate,
                now: now
            )) ?? []
            if synced.contains(where: { !$0.updatedRollingEntitlementIds.isEmpty }) {
                reload()
                scheduleNotificationReconcile()
            } else {
                reloadTrackingMutation(affectedOfferId: offerId)
            }
            let txCount = synced.reduce(0) { $0 + $1.appliedSnapshots.count }
            activeToast = WorkspaceToast(
                message: txCount > 0
                    ? "已开启消费推送自动累加（补充 \(txCount) 笔）"
                    : "已开启消费推送自动累加"
            )
        }
    }

    public func setReminderLevel(offerId: String, level: ReminderLevel) throws {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let now = nextTimestamp()
        let existing = activeParticipation(for: offerId)
        let periodKey = existing?.periodKey ?? catalog.offerMeta[offerId]?.periodKey ?? currentPeriodKey
        let holdingId = existing?.subjectHoldingId ?? matchedHoldingId(for: offer)
        do {
            if existing?.trackingEnabled != true {
                _ = try walletRepo.enableTrackingAndReminders(
                    offerId: offerId,
                    periodKey: periodKey,
                    subjectHoldingId: holdingId,
                    reminderLevel: level,
                    now: now
                )
            } else {
                _ = try walletRepo.setReminderLevel(
                    offerId: offerId,
                    periodKey: periodKey,
                    subjectHoldingId: holdingId,
                    level: level,
                    now: now
                )
            }
        } catch {
            throw mapCoreError(error, defaultMessage: "更新提醒级别失败。")
        }
        reloadTrackingMutation(affectedOfferId: offerId)
        activeToast = WorkspaceToast(message: "已设为「\(reminderLevelDisplay(level))」")
    }

    @discardableResult
    public func savePersonalReminder(
        offerId: String,
        fireAt: Date,
        label: String?
    ) throws -> PersonalReminderTime {
        guard let part = activeParticipation(for: offerId), part.trackingEnabled else {
            throw WorkspaceWriteError.staleState("请先开启活动跟踪后再添加个人提醒。")
        }
        let now = nextTimestamp()
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reminder = PersonalReminderTime(
            fireAt: ISO8601Timestamp.string(from: fireAt),
            timeZone: previewZone.identifier,
            enabled: true,
            label: (trimmedLabel?.isEmpty == false) ? trimmedLabel : "个人提醒",
            target: .independentMemo,
            updatedAt: now
        )
        do {
            _ = try walletRepo.savePersonalReminder(reminder, basedOn: part, now: now)
        } catch {
            throw mapCoreError(error, defaultMessage: "个人提醒时间需晚于当前时间且早于活动截止日期。")
        }
        reloadTrackingMutation(affectedOfferId: offerId)
        activeToast = WorkspaceToast(message: "已添加个人提醒（与官方规则独立叠加）")
        return reminder
    }

    public func togglePersonalReminder(offerId: String, id: String, enabled: Bool) throws {
        guard let part = activeParticipation(for: offerId),
              var reminder = part.personalReminders.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应个人提醒。")
        }
        let now = nextTimestamp()
        reminder.enabled = enabled
        do {
            _ = try walletRepo.savePersonalReminder(reminder, basedOn: part, now: now)
        } catch {
            throw mapCoreError(error, defaultMessage: "更新个人提醒状态失败。")
        }
        reloadTrackingMutation(affectedOfferId: offerId)
        activeToast = WorkspaceToast(message: enabled ? "已开启个人提醒" : "已关闭个人提醒")
    }

    public func deletePersonalReminder(offerId: String, id: String) throws {
        guard let part = activeParticipation(for: offerId),
              var reminder = part.personalReminders.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应个人提醒。")
        }
        let now = nextTimestamp()
        reminder.enabled = false
        reminder.deletedAt = now
        do {
            _ = try walletRepo.savePersonalReminder(reminder, basedOn: part, now: now)
        } catch {
            throw mapCoreError(error, defaultMessage: "删除个人提醒失败。")
        }
        reloadTrackingMutation(affectedOfferId: offerId)
        activeToast = WorkspaceToast(message: "已移除个人提醒")
    }

    // MARK: - Wallet Mutations (M6)

    @discardableResult
    public func deductSharedPool(entitlementId: String, minorUnits: Int64) throws -> TargetedUndoToken {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应共享权益。")
        }
        guard item.family == .allowancePool,
              let currentBalance = item.effectivePoolBalance(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier) else {
            throw WorkspaceWriteError.invalidQuantity("仅共享额度支持按数量扣减。")
        }
        let unit = currentBalance.unit
        let (updated, token) = try recordManualUse(
            entitlementId: entitlementId, deltaMinorUnits: minorUnits > 0 ? -minorUnits : 0,
            unit: unit, errorMessage: "扣减数量无效或超出剩余余额。"
        )
        let remainder = updated.effectivePoolBalance(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier)?.formattedString ?? "0"
        activeToast = WorkspaceToast(message: "共享池已扣减，剩余 \(remainder)", undoToken: token)
        return token
    }

    @discardableResult
    public func addRollingBatch(
        entitlementId: String,
        amount: Double,
        availableFrom: CivilDate?,
        expiresAt: CivilDate,
        label: String
    ) throws -> EntitlementRecord {
        guard amount > 0 else {
            throw WorkspaceWriteError.invalidQuantity("批次数量必须大于 0。")
        }
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }),
              item.family == .allowancePool else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益池。")
        }
        let unit = item.rewardMetadata.rollingExpiryRule?.unit
            ?? item.effectivePoolBalance(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier)?.unit
            ?? .points
        let qty = ScaledQuantity(double: amount, unit: unit)
        let now = nextTimestamp()
        let updated: EntitlementRecord
        do {
            updated = try walletRepo.recordRollingBatchGrant(
                entitlementId: entitlementId,
                label: label,
                quantity: qty,
                availableFrom: availableFrom,
                expiresAt: expiresAt,
                asOf: referenceDate,
                now: now
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "录入新批次失败，请重试。")
        }
        applyUpdatedEntitlement(updated)
        activeToast = WorkspaceToast(message: "已录入 \(qty.formattedString)（\(expiresAt.month)月\(expiresAt.day)日过期）")
        return updated
    }

    @discardableResult
    public func deductFromPool(entitlementId: String, amount: Double) throws -> TargetedUndoToken {
        guard amount > 0 else {
            throw WorkspaceWriteError.invalidQuantity("扣减数量必须大于 0。")
        }
        let minorUnits = ScaledQuantity(double: amount, unit: .points).minorUnits
        return try deductSharedPool(entitlementId: entitlementId, minorUnits: minorUnits)
    }

    public func calibrateBalance(entitlementId: String, newBalance: Double) throws {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益。")
        }
        guard !item.usesRollingBatches else {
            throw WorkspaceWriteError.invalidQuantity("滚动到期权益池按批次核算，请通过「录新批次」或「记录使用」调整余额。")
        }
        guard newBalance >= 0 else {
            throw WorkspaceWriteError.invalidQuantity("校准余额不能为负数。")
        }
        let unit: MeasureUnit = BalanceCalculator.remainingBalance(from: item.logs)?.unit
            ?? (item.family == .pointsMilesAccount ? .miles : .points)
        let qty = ScaledQuantity(double: newBalance, unit: unit)
        let now = nextTimestamp()
        let checkpoint = EntitlementLogEntry(
            kind: .calibration,
            deltaMinorUnits: qty.minorUnits,
            unit: unit,
            effectiveAt: now,
            origin: .manualMac,
            createdAt: now
        )
        let updated: EntitlementRecord
        do {
            updated = try walletRepo.recordBalanceCheckpoint(
                entitlementId: entitlementId,
                checkpoint: checkpoint,
                basedOn: item,
                now: now
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "校准余额失败，请刷新后重试。")
        }
        applyUpdatedEntitlement(updated)
        activeToast = WorkspaceToast(message: "余额已校准为 \(qty.formattedString)")
    }

    public func updateHolding(
        id: String,
        name: String,
        last4: String?,
        region: String?,
        annualFee: CardAnnualFee?? = nil,
        billingCycle: CardBillingCycle?? = nil,
        isPrimaryCard: Bool?? = nil,
        basedOn base: HoldingRecord? = nil
    ) throws {
        guard let existing = base ?? holdings.first(where: { $0.id == id }), existing.id == id else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片或账户。")
        }
        var draft = existing
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw WorkspaceWriteError.invalidQuantity("名称不能为空。")
        }
        draft.name = trimmedName
        let trimmedLast4 = last4?.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.last4 = (trimmedLast4?.isEmpty == false) ? trimmedLast4 : nil
        let trimmedRegion = region?.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.region = (trimmedRegion?.isEmpty == false) ? trimmedRegion : nil
        if let annualFeeUpdate = annualFee {
            draft.annualFee = existing.kind == .card ? annualFeeUpdate : nil
        }
        if let billingUpdate = billingCycle {
            draft.billingCycle = existing.kind == .card ? billingUpdate : nil
        }
        if let role = isPrimaryCard, existing.kind == .card {
            draft.holdingMetadata.isPrimaryCard = role
        }
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新卡片资料失败。")
        }
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: "已更新「\(trimmedName)」资料")
    }

    public func toggleCardRepaymentPaid(holdingId: String) throws {
        guard let existing = holdings.first(where: { $0.id == holdingId && $0.active }),
              existing.kind == .card,
              var cycle = existing.billingCycle,
              let due = cycle.currentDueDate(asOf: referenceDate) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片的还款日设置。")
        }
        let nextPaid = !cycle.isPaidForCurrentCycle(asOf: referenceDate)
        cycle.setPaidForCurrentCycle(nextPaid, asOf: referenceDate)
        var draft = existing
        draft.billingCycle = cycle
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新还款状态失败。")
        }
        reload()
        scheduleNotificationReconcile()
        let dueLabel = "\(due.month)月\(due.day)日"
        activeToast = WorkspaceToast(
            message: nextPaid
                ? "已标记「\(existing.name)」\(dueLabel)账单已还清"
                : "已恢复「\(existing.name)」\(dueLabel)账单为待还"
        )
    }

    public func toggleCardAutoRepay(holdingId: String) throws {
        guard let existing = holdings.first(where: { $0.id == holdingId && $0.active }),
              existing.kind == .card,
              var cycle = existing.billingCycle else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片的还款日设置。")
        }
        cycle.autoRepayEnabled.toggle()
        var draft = existing
        draft.billingCycle = cycle
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新自动还款状态失败。")
        }
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: cycle.autoRepayEnabled ? "已标记该卡开启自动还款" : "已取消该卡自动还款标记")
    }

    public func toggleCardRepaymentReminderMute(holdingId: String) throws {
        guard let existing = holdings.first(where: { $0.id == holdingId && $0.active }),
              existing.kind == .card,
              var cycle = existing.billingCycle else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片的还款日设置。")
        }
        cycle.reminderMuted.toggle()
        var draft = existing
        draft.billingCycle = cycle
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新还款提醒失败。")
        }
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: cycle.reminderMuted ? "已关闭该卡还款通知（待办仍保留）" : "已开启该卡还款到期通知")
    }

    public func toggleCardAnnualFeeWaived(holdingId: String) throws {
        guard let existing = holdings.first(where: { $0.id == holdingId && $0.active }),
              existing.kind == .card,
              var fee = existing.annualFee,
              fee.policy == .charged else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片的年费设置。")
        }
        let nextWaived = !fee.isWaivedForCurrentCycle(asOf: referenceDate)
        fee.setWaivedForCurrentCycle(nextWaived, asOf: referenceDate)
        var draft = existing
        draft.annualFee = fee
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新年费状态失败。")
        }
        reload()
        scheduleNotificationReconcile()
        let cycleLabel = fee.nextBillingDate(asOf: referenceDate).map { "\($0.year)年\($0.month)月\($0.day)日轮次" } ?? "当前轮次"
        activeToast = WorkspaceToast(
            message: nextWaived
                ? "已标记「\(existing.name)」\(cycleLabel)免年费"
                : "已恢复「\(existing.name)」\(cycleLabel)为未免年费"
        )
    }

    public func toggleCardAnnualFeeReminderMute(holdingId: String) throws {
        guard let existing = holdings.first(where: { $0.id == holdingId && $0.active }),
              existing.kind == .card,
              var fee = existing.annualFee,
              fee.policy == .charged else {
            throw WorkspaceWriteError.recordNotFound("未找到对应卡片的年费设置。")
        }
        let nextMuted = !fee.reminderMuted
        fee.reminderMuted = nextMuted
        var draft = existing
        draft.annualFee = fee
        do {
            _ = try walletRepo.saveHolding(draft, basedOn: existing, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "更新年费提醒失败。")
        }
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: nextMuted ? "已静音该卡年费通知（待办仍保留）" : "已开启该卡年费到期通知")
    }

    public func toggleEntitlementMute(id: String) throws {
        guard let item = entitlements.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益。")
        }
        let nextMuted = !item.muted
        let updated = try walletRepo.setEntitlementMuted(entitlementId: id, muted: nextMuted, now: nextTimestamp())
        applyUpdatedEntitlement(updated)
        activeToast = WorkspaceToast(message: nextMuted ? "已静音该权益通知（待办仍保留）" : "已恢复该权益到期通知")
    }

    public func recordManualClaim(entitlementId: String, expectedPayoutDeadline: String?) throws {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益。")
        }
        let updated: EntitlementRecord
        do {
            updated = try walletRepo.recordManualClaim(
                entitlementId: entitlementId,
                basedOn: item,
                expectedPayoutDeadline: expectedPayoutDeadline,
                now: nextTimestamp()
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "确认领取失败，当前状态可能已变更。")
        }
        applyUpdatedEntitlement(updated)
        activeToast = WorkspaceToast(message: "已标记领取，等待发放")
    }

    @discardableResult
    public func recordManualDelivery(
        entitlementId: String,
        credentialCode: String?,
        expiresAt: String?
    ) throws -> EntitlementRecord {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益。")
        }
        let result: (fulfilledSource: EntitlementRecord, delivered: EntitlementRecord)
        do {
            result = try walletRepo.recordManualDelivery(
                entitlementId: entitlementId,
                basedOn: item,
                deliveredFamily: .voucherInstance,
                credentialCode: credentialCode,
                expiresAt: expiresAt,
                now: nextTimestamp()
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "记录到账失败。")
        }
        reload()
        activeToast = WorkspaceToast(message: "已记录到账，原阶段转为「已兑现」")
        return result.delivered
    }

    public func pairVoucherCode(_ code: String, basedOn voucher: EntitlementRecord) throws {
        defer { reload() }
        try walletRepo.pairVoucherCode(code, basedOn: voucher)
    }

    @discardableResult
    public func markVoucherUsed(entitlementId: String) throws -> TargetedUndoToken {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应优惠券。")
        }
        guard item.family == .voucherInstance else {
            throw WorkspaceWriteError.invalidQuantity("仅单张优惠券支持直接标记已使用。")
        }
        let (_, token) = try recordManualUse(
            entitlementId: entitlementId, deltaMinorUnits: -100, unit: .count, errorMessage: "该优惠券已不在可用状态。"
        )
        activeToast = WorkspaceToast(message: "已标记「\(item.title)」为已使用", undoToken: token)
        return token
    }

    // MARK: - Offer Governance, Manual Creation, Series Ignore & 30-Day Trash (M5 / M8 / M9)

    @discardableResult
    public func createManualOffer(
        issuer: String,
        title: String,
        benefit: String,
        category: OfferCategory,
        deadline: String?,
        cadence: String?,
        path: String?,
        notes: String?
    ) throws -> OfferRecord {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBenefit = benefit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedBenefit.isEmpty else {
            throw WorkspaceWriteError.invalidQuantity("请填写活动名称和具体优惠内容。")
        }
        let now = nextTimestamp()
        let offer = OfferRecord(
            issuer: issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "个人记录" : issuer,
            title: trimmedTitle,
            benefit: trimmedBenefit,
            category: category,
            cadence: cadence?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            deadline: deadline?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            path: path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            userNotes: notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            publishedAt: now,
            createdAt: now,
            isManual: true
        )
        let inserted = try offerRepo.insertOffer(offer)
        reload()
        selectedOfferId = inserted.id
        activeToast = WorkspaceToast(message: "已新增活动「\(inserted.title)」")
        return inserted
    }

    private func preparedDedupCandidates() -> (
        active: [HardCandidateFilter.PreparedCandidate],
        dismissed: [HardCandidateFilter.PreparedCandidate],
        trashed: [HardCandidateFilter.PreparedCandidate]
    ) {
        if let cached = cachedDedupCandidates, cached.revision == revision {
            return (cached.active, cached.dismissed, cached.trashed)
        }
        let prepared = (
            active: HardCandidateFilter.prepareCandidates(activeOffers),
            dismissed: HardCandidateFilter.prepareCandidates(dismissedOffers),
            trashed: HardCandidateFilter.prepareCandidates(trashedOffers, includeDeleted: true)
        )
        cachedDedupCandidates = (revision, prepared.active, prepared.dismissed, prepared.trashed)
        return prepared
    }

    /// Runs `HardCandidateFilter` (Stage-1/Stage-2 candidate recall + deterministic fast path)
    /// against active, dismissed, and trashed offers for manual offer creation and AI preview intake.
    public func detectOfferDedupStatus(
        issuer: String,
        title: String,
        benefit: String,
        category: OfferCategory? = nil,
        deadline: String? = nil,
        path: String? = nil,
        rawText: String = ""
    ) -> AIRecognitionDedupStatus {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return .new }
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBenefit = benefit.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedDeadline = deadline?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let urls = IssuerRegistry.extractOrderedURLs(from: [trimmedPath ?? "", rawText].joined(separator: " "))

        let target = CandidateTarget(
            issuer: trimmedIssuer,
            title: trimmedTitle,
            text: "\(trimmedBenefit) \(trimmedPath ?? "")",
            category: category,
            deadline: trimmedDeadline,
            urls: urls,
            receivedAt: ISO8601Timestamp.string(from: previewInstant)
        )

        let prepared = preparedDedupCandidates()
        func match(in pool: [HardCandidateFilter.PreparedCandidate]) -> OfferRecord? {
            guard !pool.isEmpty else { return nil }
            let candidates = HardCandidateFilter.selectCandidates(
                for: target,
                fromPrepared: pool,
                mode: .offerDedup
            )
            return HardCandidateFilter.deterministicOfferMatch(
                for: target,
                benefit: trimmedBenefit,
                from: candidates
            )
        }

        if let existing = match(in: prepared.active) {
            return .merge(existingOfferId: existing.id, title: existing.title)
        }
        if let dismissed = match(in: prepared.dismissed) {
            return .dismissed(offerId: dismissed.id)
        }
        if let trashed = match(in: prepared.trashed) {
            return .inTrash(offerId: trashed.id)
        }
        return .new
    }

    /// Off-main-thread variant of `detectOfferDedupStatus` so typing in manual/AI forms never stalls `@MainActor`.
    public func detectOfferDedupStatusAsync(
        issuer: String,
        title: String,
        benefit: String,
        category: OfferCategory? = nil,
        deadline: String? = nil,
        path: String? = nil,
        rawText: String = ""
    ) async -> AIRecognitionDedupStatus {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return .new }
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBenefit = benefit.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedDeadline = deadline?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let receivedISO = ISO8601Timestamp.string(from: previewInstant)
        let rev = revision

        let existingPrepared: (
            active: [HardCandidateFilter.PreparedCandidate],
            dismissed: [HardCandidateFilter.PreparedCandidate],
            trashed: [HardCandidateFilter.PreparedCandidate]
        )? = (cachedDedupCandidates?.revision == rev)
            ? (cachedDedupCandidates!.active, cachedDedupCandidates!.dismissed, cachedDedupCandidates!.trashed)
            : nil
        let rawOffersSnapshot = existingPrepared == nil ? (activeOffers, dismissedOffers, trashedOffers) : nil

        let (status, newlyPrepared) = await Task.detached(priority: .userInitiated) {
            let prepared: (
                active: [HardCandidateFilter.PreparedCandidate],
                dismissed: [HardCandidateFilter.PreparedCandidate],
                trashed: [HardCandidateFilter.PreparedCandidate]
            )
            let builtNew: (
                active: [HardCandidateFilter.PreparedCandidate],
                dismissed: [HardCandidateFilter.PreparedCandidate],
                trashed: [HardCandidateFilter.PreparedCandidate]
            )?
            if let existingPrepared {
                prepared = existingPrepared
                builtNew = nil
            } else if let raw = rawOffersSnapshot {
                let built = (
                    active: HardCandidateFilter.prepareCandidates(raw.0),
                    dismissed: HardCandidateFilter.prepareCandidates(raw.1),
                    trashed: HardCandidateFilter.prepareCandidates(raw.2, includeDeleted: true)
                )
                prepared = built
                builtNew = built
            } else {
                prepared = ([], [], [])
                builtNew = nil
            }

            let urls = IssuerRegistry.extractOrderedURLs(from: [trimmedPath ?? "", rawText].joined(separator: " "))
            let target = CandidateTarget(
                issuer: trimmedIssuer,
                title: trimmedTitle,
                text: "\(trimmedBenefit) \(trimmedPath ?? "")",
                category: category,
                deadline: trimmedDeadline,
                urls: urls,
                receivedAt: receivedISO
            )
            func match(in pool: [HardCandidateFilter.PreparedCandidate]) -> OfferRecord? {
                guard !pool.isEmpty else { return nil }
                let candidates = HardCandidateFilter.selectCandidates(
                    for: target,
                    fromPrepared: pool,
                    mode: .offerDedup
                )
                return HardCandidateFilter.deterministicOfferMatch(
                    for: target,
                    benefit: trimmedBenefit,
                    from: candidates
                )
            }
            let result: AIRecognitionDedupStatus
            if let existing = match(in: prepared.active) {
                result = .merge(existingOfferId: existing.id, title: existing.title)
            } else if let dismissed = match(in: prepared.dismissed) {
                result = .dismissed(offerId: dismissed.id)
            } else if let trashed = match(in: prepared.trashed) {
                result = .inTrash(offerId: trashed.id)
            } else {
                result = .new
            }
            return (result, builtNew)
        }.value

        if let newlyPrepared, revision == rev {
            cachedDedupCandidates = (rev, newlyPrepared.active, newlyPrepared.dismissed, newlyPrepared.trashed)
        }
        return status
    }

    @discardableResult
    public func mergeManualOfferInput(
        into offerId: String,
        title: String,
        benefit: String,
        deadline: String?,
        cadence: String?,
        path: String?,
        notes: String?
    ) throws -> OfferRecord {
        guard let existing = try offerRepo.fetchOffer(id: offerId), existing.deletedAt == nil else {
            throw WorkspaceWriteError.recordNotFound("未找到要合并的已有活动。")
        }
        let now = nextTimestamp()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBenefit = benefit.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDeadline = deadline?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedCadence = cadence?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        let noteLines = [
            trimmedTitle.isEmpty ? nil : trimmedTitle,
            trimmedBenefit.isEmpty ? nil : trimmedBenefit,
            trimmedPath.map { "路径：\($0)" },
            trimmedNotes.map { "备注：\($0)" },
        ].compactMap { $0 }
        let rawText = noteLines.isEmpty ? existing.title : noteLines.joined(separator: " · ")

        let srcId = "src-manual-\(UUID().uuidString.prefix(8))"
        _ = try? sourceRepo.captureSource(
            SourceRecord(
                id: srcId,
                kind: .manual,
                streamKey: "manual:form",
                senderId: "手动新建合并",
                receivedAt: now,
                discoverStatus: .done,
                factStatus: .done,
                rawText: rawText
            ),
            now: now
        )
        let evidence = OfferEvidence(
            sourceId: srcId,
            blockId: "B1",
            kind: .official,
            note: rawText,
            observedAt: now
        )
        var updated = try offerRepo.applyAIEnrichment(
            offerId: offerId,
            updatedCadence: existing.cadence == nil ? trimmedCadence : nil,
            updatedDeadline: existing.deadline == nil ? trimmedDeadline : nil,
            updatedPath: existing.path == nil ? trimmedPath : nil,
            newEvidence: [evidence],
            now: now
        )
        if let trimmedNotes, existing.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            updated = try offerRepo.updateUserNotes(offerId: offerId, notes: trimmedNotes, basedOn: updated, now: now)
        }
        reload()
        selectedOfferId = updated.id
        activeToast = WorkspaceToast(message: "已将新来源合并到「\(updated.title)」")
        return updated
    }

    @discardableResult
    public func createManualEntitlement(
        issuer: String,
        title: String,
        valueDisplay: String,
        family: WalletFamily,
        holdingId: String?,
        expiresAt: String?,
        credentialCode: String?,
        initialPoints: Double?,
        spendNotice: CardSpendNotice? = nil
    ) throws -> EntitlementRecord {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVal = valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        var issuer = issuer
        if let spendNotice {
            guard family == .standingPrivilege, !spendNotice.items.isEmpty,
                  let card = holdings.first(where: { $0.id == holdingId && $0.active && $0.kind == .card }) else {
                throw WorkspaceWriteError.invalidQuantity("请选择有效卡片并填写刷卡提醒。")
            }
            issuer = card.institution
        }
        guard !trimmedTitle.isEmpty else {
            throw WorkspaceWriteError.invalidQuantity("请填写权益名称。")
        }
        let now = nextTimestamp()
        var logs: [EntitlementLogEntry] = []
        if family == .allowancePool, let pts = initialPoints, pts >= 0 {
            let qty = ScaledQuantity(double: pts, unit: .points)
            logs.append(
                EntitlementLogEntry(
                    kind: .grant,
                    deltaMinorUnits: qty.minorUnits,
                    unit: .points,
                    effectiveAt: now,
                    origin: .manualMac,
                    createdAt: now
                )
            )
        } else if family == .pointsMilesAccount, let miles = initialPoints, miles >= 0 {
            let qty = ScaledQuantity(double: miles, unit: .miles)
            logs.append(
                EntitlementLogEntry(
                    kind: .calibration,
                    deltaMinorUnits: qty.minorUnits,
                    unit: .miles,
                    effectiveAt: now,
                    origin: .manualMac,
                    createdAt: now
                )
            )
        }
        let ruleText = spendNotice.map { notice in
            var lines = notice.items.map { "\($0.label)：\($0.text)" }
            if let calculation = notice.calculation { lines.append("折算依据：\(calculation)") }
            return lines.joined(separator: "\n")
        }
        let record = EntitlementRecord(
            family: family,
            issuer: issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "个人记录" : issuer,
            title: trimmedTitle,
            valueDisplay: ruleText ?? (trimmedVal.isEmpty ? "1 份" : trimmedVal),
            credentialCode: credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            linkedHoldingIds: holdingId.map { [$0] } ?? [],
            expiresAt: expiresAt?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            rewardMetadata: spendNotice.map { RewardMetadata(cardSpendNotice: $0) },
            logs: logs,
            state: .available,
            createdAt: now,
            lockedFields: spendNotice == nil ? [] : ["title", "value_display", "linked_holding_ids"]
        )
        let granted = try walletRepo.grantEntitlements([record], now: now)
        reload()
        guard let saved = granted.first else {
            throw WorkspaceWriteError.staleState("保存权益失败。")
        }
        activeToast = WorkspaceToast(message: "已新增权益「\(saved.title)」")
        return saved
    }

    @discardableResult
    public func createManualHolding(
        kind: HoldingKind,
        institution: String,
        name: String,
        network: CardNetwork?,
        tier: CardTier?,
        cardType: CardType?,
        last4: String?,
        region: String?,
        annualFee: CardAnnualFee? = nil
    ) throws -> HoldingRecord {
        let trimmedInst = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInst.isEmpty, !trimmedName.isEmpty else {
            throw WorkspaceWriteError.invalidQuantity("请填写机构与卡片/账户名称。")
        }
        let now = nextTimestamp()
        let holding = HoldingRecord(
            kind: kind,
            institution: trimmedInst,
            name: trimmedName,
            network: network,
            tier: tier,
            cardType: cardType,
            last4: last4?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            region: region?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            annualFee: kind == .card ? annualFee : nil,
            createdAt: now,
            updatedAt: now
        )
        let saved = try walletRepo.saveHolding(holding, now: now)
        if saved.kind != .card && isAirlineInstitution(saved.canonicalInstitution) {
            _ = try createAirlineMileageEntitlementIfNeeded(for: saved, now: now)
        }
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: "已录入「\(saved.canonicalInstitution) · \(saved.name)」")
        return saved
    }

    /// Ensures a non-card airline holding has a linked `.pointsMilesAccount` entitlement so users
    /// can always open the Airline Member Account popover and run official login/sync.
    @discardableResult
    public func ensureAirlineMileageAccount(for holding: HoldingRecord) throws -> EntitlementRecord {
        if let existing = entitlements.first(where: {
            $0.family == .pointsMilesAccount && $0.deletedAt == nil && $0.linkedHoldingIds.contains(holding.id)
        }) {
            return existing
        }
        let now = nextTimestamp()
        let created = try createAirlineMileageEntitlementIfNeeded(for: holding, now: now)
        reload()
        return created
    }

    private func isAirlineInstitution(_ issuer: String) -> Bool {
        IssuerRegistry.matchKnownIssuer(rawIssuer: issuer)?.domain == .airline
            || AirlineMileageCatalog.preset(for: issuer) != nil
    }

    private func createAirlineMileageEntitlementIfNeeded(
        for holding: HoldingRecord,
        now: String
    ) throws -> EntitlementRecord {
        let canonical = holding.canonicalInstitution
        let preset = AirlineMileageCatalog.preset(for: canonical)
        let programName = preset?.programName ?? holding.name
        let memberDisplay: String? = holding.last4.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let meta = AirlineMetadata(
            programName: programName,
            memberNumber: memberDisplay,
            accountTimeZone: preset?.timeZoneIdentifier ?? "Asia/Shanghai"
        )
        let record = EntitlementRecord(
            originKey: "airline-account:\(holding.id)",
            family: .pointsMilesAccount,
            issuer: canonical,
            title: "\(programName)会员账户",
            valueDisplay: "未刷新",
            linkedHoldingIds: [holding.id],
            airlineMetadata: meta,
            state: .available,
            createdAt: now
        )
        let granted = try walletRepo.grantEntitlements([record], now: now)
        guard let saved = granted.first else {
            throw WorkspaceWriteError.staleState("创建航司里程账户失败。")
        }
        return saved
    }

    public func updateOfferFields(offerId: String, patch: OfferFieldPatch) throws {
        guard let base = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let updated: OfferRecord
        do {
            updated = try offerRepo.updateOfferFields(offerId: offerId, patch: patch, basedOn: base, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "保存修改失败，请刷新后重试。")
        }
        applyUpdatedOffer(updated)
        activeToast = WorkspaceToast(message: "已保存修改并锁定已编辑字段")
    }

    public func unlockOfferField(offerId: String, fieldKey: String) throws {
        guard let base = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let updated: OfferRecord
        do {
            updated = try offerRepo.unlockOfferField(offerId: offerId, fieldKey: fieldKey, basedOn: base, now: nextTimestamp())
        } catch {
            throw mapCoreError(error, defaultMessage: "解锁字段失败。")
        }
        applyUpdatedOffer(updated)
        activeToast = WorkspaceToast(message: "已解锁字段（保留当前内容，允许后续分析更新）")
    }

    public func setFitOverride(offerId: String, override: FitOverride?) throws {
        let updated = try offerRepo.setFitOverride(offerId: offerId, override: override, now: nextTimestamp())
        applyUpdatedOffer(updated)
        let label = override == nil ? "恢复自动判断" : (override == .eligible ? "手动标为适用" : "手动标为不适用")
        activeToast = WorkspaceToast(message: "资格已更新：\(label)")
    }

    public func updateUserNotes(offerId: String, notes: String?) throws {
        guard let base = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let normalized = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let updated = try offerRepo.updateUserNotes(offerId: offerId, notes: normalized, basedOn: base, now: nextTimestamp())
        applyUpdatedOffer(updated)
        activeToast = WorkspaceToast(message: normalized == nil ? "已清空备注" : "已保存个人备注")
    }

    @discardableResult
    public func setOfferDismissed(offerId: String, dismissed: Bool) throws -> TargetedUndoToken {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let updated = try offerRepo.setDismissed(offerId: offerId, dismissed: dismissed, now: nextTimestamp())
        applyUpdatedOffer(updated)
        let token = TargetedUndoToken(kind: .offerDismissal(offerId: offerId, previousDismissed: offer.isDismissed))
        activeToast = WorkspaceToast(
            message: dismissed ? "已隐藏「\(offer.title)」（可在设置恢复）" : "已恢复「\(offer.title)」到发现",
            undoToken: token
        )
        return token
    }

    @discardableResult
    public func ignoreSeries(for offerId: String) throws -> TargetedUndoToken {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let key = offer.effectiveSeriesKey
        let updatedProfile = try walletRepo.ignoreSeries(key: key, now: nextTimestamp())
        applyUpdatedUserProfile(updatedProfile)
        let token = TargetedUndoToken(kind: .seriesIgnore(seriesKey: key))
        activeToast = WorkspaceToast(message: "已永久忽略系列「\(offer.title)」", undoToken: token)
        return token
    }

    public func unignoreSeries(key: String) throws {
        let updatedProfile = try walletRepo.unignoreSeries(key: key, now: nextTimestamp())
        applyUpdatedUserProfile(updatedProfile)
        activeToast = WorkspaceToast(message: "已恢复该系列活动展示")
    }

    public func mergeOffer(sourceOfferId: String, into targetOfferId: String) throws {
        do {
            _ = try offerRepo.mergeOffers(
                sourceOfferId: sourceOfferId,
                into: targetOfferId,
                resolution: OfferMergeResolution(userNotes: .combine()),
                now: nextTimestamp()
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "合并活动失败，请检查是否存在已拆分限制。")
        }
        reload()
        selectedOfferId = targetOfferId
        activeToast = WorkspaceToast(message: "已将重复活动合并并吸收原文证据")
    }

    public func splitOfferEvidence(
        offerId: String,
        sourceIds: Set<String>,
        newTitle: String?,
        newBenefit: String?
    ) throws -> OfferRecord {
        let result: (remaining: OfferRecord, splitOff: OfferRecord)
        do {
            result = try offerRepo.splitEvidence(
                from: offerId,
                sourceIds: sourceIds,
                newTitle: newTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                newBenefit: newBenefit?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                now: nextTimestamp()
            )
        } catch {
            throw mapCoreError(error, defaultMessage: "拆分来源失败，请至少保留一条原来源。")
        }
        reload()
        activeToast = WorkspaceToast(message: "已拆分为独立活动「\(result.splitOff.title)」")
        return result.splitOff
    }

    // MARK: - 30-Day Trash (Offers & Entitlements)

    @discardableResult
    public func softDeleteOffer(id: String) throws -> TargetedUndoToken {
        guard offers.contains(where: { $0.id == id && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        let undo = try offerRepo.softDeleteOffer(offerId: id, now: nextTimestamp(), undoTTLSeconds: 60)
        reload()
        scheduleNotificationReconcile()
        if selectedOfferId == id {
            selectedOfferId = filteredDiscoveryOffers().first?.id
        }
        let token = TargetedUndoToken(kind: .offerSoftDelete(offerId: id, undo: undo))
        activeToast = WorkspaceToast(message: "已移入回收站（30 天内可恢复）", undoToken: token)
        return token
    }

    @discardableResult
    public func softDeleteEntitlement(id: String) throws -> TargetedUndoToken {
        guard entitlements.contains(where: { $0.id == id && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应权益。")
        }
        _ = try walletRepo.softDeleteEntitlement(id: id, now: nextTimestamp())
        reload()
        let token = TargetedUndoToken(kind: .entitlementSoftDelete(entitlementId: id))
        activeToast = WorkspaceToast(message: "权益已移入回收站（30 天内可恢复）", undoToken: token)
        return token
    }

    public func restoreOffers(ids: [String]) throws {
        let restored = try offerRepo.restoreOffers(offerIds: ids, now: nextTimestamp())
        reload()
        scheduleNotificationReconcile()
        activeToast = WorkspaceToast(message: "已恢复 \(restored.count) 条活动")
    }

    public func restoreEntitlements(ids: [String]) throws {
        let restored = try walletRepo.restoreEntitlements(ids: ids, now: nextTimestamp())
        reload()
        activeToast = WorkspaceToast(message: "已恢复 \(restored.count) 项权益")
    }

    public func purgeOffer(id: String) throws {
        try offerRepo.purgeOffer(offerId: id, attachmentStore: runtime?.attachmentStore)
        reload()
        activeToast = WorkspaceToast(message: "已彻底删除活动（独立权益已保留）")
    }

    public func purgeEntitlement(id: String) throws {
        try walletRepo.purgeEntitlement(id: id, now: nextTimestamp(), attachmentStore: runtime?.attachmentStore)
        reload()
        activeToast = WorkspaceToast(message: "已彻底删除权益")
    }

    public func emptyTrash() throws {
        let res = try offerRepo.emptyTrash(now: nextTimestamp(), attachmentStore: runtime?.attachmentStore)
        reload()
        activeToast = WorkspaceToast(message: "已清空回收站（活动 \(res.offersPurged) 条 · 权益 \(res.entitlementsPurged) 项）")
    }

    // MARK: - F5 Local Export (Real LibraryExporter)

    public func exportLibraryJSON() -> String {
        (try? LibraryExporter.exportJSON(container: container, now: nextTimestamp())) ?? "{}"
    }

    public func exportLibraryMarkdown() -> String {
        (try? LibraryExporter.exportMarkdown(container: container, now: nextTimestamp())) ?? ""
    }

    /// Exports the full library off `@MainActor` so Settings preview / copy never stalls the UI thread.
    public func exportLibraryAsync(asJSON: Bool) async -> String {
        let db = container
        let stamp = nextTimestamp()
        return await Task.detached(priority: .userInitiated) {
            if asJSON {
                return (try? LibraryExporter.exportJSON(container: db, now: stamp)) ?? "{}"
            } else {
                return (try? LibraryExporter.exportMarkdown(container: db, now: stamp)) ?? ""
            }
        }.value
    }

    // MARK: - Non-Jumping New Arrival Banner

    public func simulateNewArrival() {
        newArrivalSequence += 1
        let now = "2026-12-18T02:\(String(format: "%02d", 30 + (newArrivalSequence % 20))):00Z"
        let offer = OfferRecord(
            id: "offer-new-arrival-\(newArrivalSequence)",
            issuer: "招商银行",
            title: "岁末午间轻食立减（新到）",
            benefit: "指定轻食满 ¥50 减 ¥15",
            category: .directDiscount,
            audience: .existingCustomer,
            cadence: "活动期 2 次",
            deadline: "2026-12-31",
            path: "掌上生活 → 午间轻食",
            fitPredicate: FitPredicate(
                clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum)]
            ),
            evidence: [
                OfferEvidence(
                    sourceId: "src-arrival-\(newArrivalSequence)",
                    blockId: "B1",
                    kind: .official,
                    note: "本机实时识别新到活动：即日起至 12 月 31 日，招行白金卡用户在指定轻食商户消费满 50 元立减 15 元。",
                    observedAt: now
                )
            ],
            publishedAt: now,
            createdAt: now
        )
        if let inserted = try? offerRepo.insertOffer(offer) {
            reload()
            // Preserve current reading selection; surface non-jumping banner instead.
            pendingNewArrivalOfferId = inserted.id
            pendingNewArrivalCount += 1
        }
    }

    public func acknowledgeNewArrival(jumpToOffer: Bool = true) {
        let target = pendingNewArrivalOfferId
        pendingNewArrivalOfferId = nil
        pendingNewArrivalCount = 0
        if jumpToOffer, let target {
            selectedSpace = .discovery
            selectedInstitutionKey = nil
            discoveryScope = .discovery
            selectedOfferId = target
            offerProgrammaticScrollNonce &+= 1
        }
    }

    // MARK: - Operations & Profile Controls

    public func toggleRecognitionPaused() {
        isRecognitionPaused.toggle()
        runtime?.isPaused = isRecognitionPaused
        if !isRecognitionPaused, let runtime {
            Task { await runtime.pollMessagesAndProcessPending() }
        }
        activeToast = WorkspaceToast(message: isRecognitionPaused ? "已暂停本机识别（采集不受影响）" : "已恢复本机识别")
    }

    public func retryFailedSources() {
        let count = (try? sourceRepo.retryFailedSources(now: nextTimestamp())) ?? 0
        scheduleAsyncStatsRefresh()
        if count > 0 {
            sourcesStateVersion += 1
            if let runtime {
                runtime.markPendingQueueDirty()
                Task { await runtime.processPendingQueue() }
            }
        }
        activeToast = WorkspaceToast(message: count > 0 ? "已重新排队 \(count) 条失败来源" : "当前没有失败项目")
    }

    public func retryPendingAttachments() {
        guard let runtime else {
            activeToast = WorkspaceToast(message: sourceHealthStats.pendingAttachmentRetryCount > 0 ? "当前为预览模式，暂无可读取的本机附件" : "当前没有待重试附件")
            return
        }
        Task { @MainActor [weak self] in
            let materialized = await runtime.retryPendingAttachments()
            guard let self else { return }
            self.sourcesStateVersion += 1
            self.scheduleAsyncStatsRefresh()
            if runtime.messagesPermission != .authorized {
                self.activeToast = WorkspaceToast(message: "需要“完全磁盘访问权限”才能重检短信附件")
            } else if materialized > 0 {
                self.activeToast = WorkspaceToast(message: "已找回 \(materialized) 条图片附件并加入识别队列")
            } else {
                self.activeToast = WorkspaceToast(message: "已检查待重试附件，暂未发现新就绪图片")
            }
        }
    }

    @discardableResult
    public func runLibraryCleanup() async throws -> LibraryCleanupReport {
        let db = container
        let attachments = runtime?.attachmentStore
        let stamp = nextTimestamp()
        let decisionTransport = await runtime?.activeLocalDecisionTransport()
        let report = try await Task.detached(priority: .userInitiated) {
            if let decisionTransport {
                return try await LibraryMaintenanceService.cleanupExistingLibraryWithAI(
                    container: db,
                    attachmentStore: attachments,
                    decisionTransport: decisionTransport,
                    now: stamp
                )
            }
            return try LibraryMaintenanceService.cleanupExistingLibrary(
                container: db,
                attachmentStore: attachments,
                now: stamp
            )
        }.value
        await reloadAsync()
        scheduleNotificationReconcile()
        return report
    }

    public func stalePendingReceiptCount(olderThanDays days: Int = 30, in receipts: [SyntheticPendingReceipt]? = nil) -> Int {
        let cutoff = previewInstant.addingTimeInterval(-Double(max(1, days)) * 86_400)
        let list = receipts ?? pendingReceipts()
        return list.filter { receipt in
            guard let ts = ISO8601Timestamp.date(from: receipt.pendingFact.createdAt) else { return false }
            return ts < cutoff
        }.count
    }

    @discardableResult
    public func dismissStalePendingReceipts(olderThanDays days: Int = 30) throws -> Int {
        let service = ReceiptConfirmationService(container: container)
        let count = try service.dismissPendingReceiptsOlderThan(days: days, now: previewInstant)
        reload()
        if count > 0 {
            showToast("已忽略 \(count) 条 \(days) 天前的历史回执")
        }
        return count
    }

    // MARK: - Production Engine Actions (AI Recognition, AI Summary, Posters, Native File Export, Notification Routing)

    public func startProductionRuntime() async {
        if let existing = productionStartupTask {
            await existing.value
            return
        }
        guard !hasStartedProductionRuntime else { return }
        // Run startup in an app-scoped Task so closing the main window mid-launch cannot cancel
        // initial snapshot loading and strand `isInitialLoading == true`.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let needsInitialLoad = self.isInitialLoading
            if needsInitialLoad {
                // Run initial SQLite snapshot load concurrently with runtime permission/diagnostic startup.
                async let snapshotTask: Void = self.reloadAsync()
                async let runtimeTask: Void = self.runtime?.start() ?? ()
                await snapshotTask
                if self.needsAnotherAsyncReload {
                    self.needsAnotherAsyncReload = false
                    await self.reloadAsync()
                }
                self.populateInitialSelectionsIfNeeded()
                self.isInitialLoading = false
                Task { @MainActor [weak self] in
                    await self?.prewarmActiveOfferSourcesAsync()
                }
                await runtimeTask
            } else {
                await self.runtime?.start()
            }
            if let runtime = self.runtime {
                if self.isRecognitionPaused != runtime.isPaused {
                    self.isRecognitionPaused = runtime.isPaused
                }
            }
            self.hasStartedProductionRuntime = true
            self.productionStartupTask = nil
        }
        productionStartupTask = task
        await task.value
    }

    public func triggerLiveMessageScan() async {
        guard let runtime else { return }
        await runtime.pollMessagesAndProcessPending(userInitiated: true)
        activeToast = WorkspaceToast(message: runtime.lastRuntimeNote)
    }

    public func triggerWxDBLiveSync() async {
        guard let runtime else { return }
        await runtime.pollWxDBAndProcessPending(userInitiated: true)
        activeToast = WorkspaceToast(message: runtime.lastRuntimeNote)
    }

    // MARK: - Airline Login & Direct API Sync

    public func isAirlineRefreshing(_ entitlementId: String) -> Bool {
        runtime?.refreshingAirlineEntitlementIDs.contains(entitlementId) ?? false
    }

    public func hasSavedAirlineCredential(_ entitlementId: String) -> Bool {
        runtime?.hasSavedAirlineCredential(entitlementId: entitlementId) ?? false
    }

    public func hasSavedAirlineLoginAccount(_ entitlementId: String) -> Bool {
        runtime?.hasSavedAirlineLoginAccount(entitlementId: entitlementId) ?? false
    }

    public func loadSavedAirlineLoginAccount(entitlementId: String) async -> AirlineLoginAccountCredential? {
        await runtime?.loadSavedAirlineLoginAccount(entitlementId: entitlementId)
    }

    public func saveAirlineLoginAccount(
        _ credential: AirlineLoginAccountCredential,
        entitlementId: String
    ) async {
        guard let runtime else { return }
        do {
            try await runtime.saveAirlineLoginAccount(credential, entitlementId: entitlementId)
        } catch {
            showToast("保存自动登录凭据失败：\(error.localizedDescription)")
        }
    }

    public func deleteSavedAirlineLoginAccount(entitlementId: String, issuerName: String? = nil) async {
        guard let runtime else { return }
        await runtime.deleteSavedAirlineLoginAccount(entitlementId: entitlementId)
        if let issuerName {
            showToast("已清除\(IssuerRegistry.canonicalName(for: issuerName))已保存的自动登录密码")
        }
    }

    public func latestAirlineSMSVerificationCode(
        forIssuer issuerName: String,
        since: Date? = nil
    ) async -> AirlineSMSVerificationCodeMatch? {
        await runtime?.latestAirlineSMSVerificationCode(forIssuer: issuerName, since: since)
    }

    @discardableResult
    public func refreshAirlineAccount(entitlementId: String) async -> AirlineDirectAPIRefreshOutcome {
        guard let runtime else {
            let msg = "当前为预览模式，无法直连航司官网接口"
            showToast(msg)
            return .failed(msg)
        }
        let outcome = await runtime.refreshAirlineAccount(entitlementId: entitlementId, userInitiated: true)
        await reloadAsync()
        switch outcome {
        case .success(let snapshot, _, _):
            let detail = snapshot.summaryNote.isEmpty ? "已更新里程余额" : snapshot.summaryNote
            showToast("\(snapshot.issuerName ?? "航司")同步完成 · \(detail)")
        case .tokenExpired(let reason), .needsWebLogin(let reason):
            showToast(reason)
        case .failed(let message):
            showToast(message)
        }
        return outcome
    }

    @discardableResult
    public func saveAirlineCredentialAndRefresh(
        _ credential: AirlineAuthSessionCredential,
        fallbackSnapshot: ParsedMileageSnapshot? = nil,
        entitlementId: String,
        deferBackgroundRefresh: Bool = false
    ) async -> AirlineDirectAPIRefreshOutcome {
        guard let runtime else {
            let msg = "当前为预览模式，无法保存航司登录态"
            showToast(msg)
            return .failed(msg)
        }
        let outcome = await runtime.saveAirlineCredentialAndRefresh(
            credential,
            fallbackSnapshot: fallbackSnapshot,
            entitlementId: entitlementId,
            deferBackgroundRefresh: deferBackgroundRefresh
        )
        await reloadAsync()
        switch outcome {
        case .success(let snapshot, _, _):
            let detail = snapshot.summaryNote.isEmpty ? "已保存登录态" : snapshot.summaryNote
            let suffix = deferBackgroundRefresh ? "（后台继续同步完整数据）" : ""
            showToast("\(credential.issuerName)登录态已保存\(suffix) · \(detail)")
        case .tokenExpired(let reason), .needsWebLogin(let reason):
            showToast(reason)
        case .failed(let message):
            showToast(message)
        }
        return outcome
    }

    public func clearAirlineSession(entitlementId: String, issuerName: String) async {
        guard let runtime else { return }
        await runtime.clearAirlineSession(entitlementId: entitlementId, issuerName: issuerName)
        showToast("已清除\(issuerName)本地登录态")
    }

    public func refreshAllAirlineAccounts() async {
        guard let runtime else { return }
        _ = await runtime.refreshDueAirlineAccounts(forceAll: true)
        await reloadAsync()
        showToast(runtime.lastRuntimeNote)
    }

    /// Completes login-first airline onboarding (Decision D3/D5): atomically persists the paired
    /// membership holding and `.pointsMilesAccount` entitlement ONLY when direct API verification
    /// or the captured login snapshot succeeds; rolls back cleanly on failure so no empty shell remains.
    @discardableResult
    public func completeAirlineOnboardingLogin(
        _ credential: AirlineAuthSessionCredential,
        fallbackSnapshot: ParsedMileageSnapshot? = nil,
        issuerName: String,
        draftEntitlementId: String,
        existingHoldingId: String? = nil,
        deferBackgroundRefresh: Bool = false
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, entitlementId: String?) {
        guard let runtime else {
            let msg = "当前为预览模式，无法保存航司登录态"
            showToast(msg)
            return (.failed(msg), nil)
        }

        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        let preset = AirlineMileageCatalog.preset(for: canonical)
        let resolvedProgram = fallbackSnapshot?.programName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? preset?.programName
            ?? canonical

        let createdPair: (holding: HoldingRecord, entitlement: EntitlementRecord)
        do {
            createdPair = try walletRepo.createOrUpdateConnectedAirlineAccount(
                entitlementId: draftEntitlementId,
                existingHoldingId: existingHoldingId,
                issuer: canonical,
                programName: resolvedProgram,
                memberNumber: fallbackSnapshot?.memberNumber,
                eliteTier: fallbackSnapshot?.tierName,
                accountTimeZone: preset?.timeZoneIdentifier ?? "Asia/Shanghai",
                now: nextTimestamp()
            )
        } catch {
            let msg = "创建航司会员账户失败：\(error.localizedDescription)"
            showToast(msg)
            return (.failed(msg), nil)
        }

        let outcome = await runtime.saveAirlineCredentialAndRefresh(
            credential,
            fallbackSnapshot: fallbackSnapshot,
            entitlementId: createdPair.entitlement.id,
            deferBackgroundRefresh: deferBackgroundRefresh
        )

        if case .success(let snapshot, _, _) = outcome {
            await reloadAsync()
            selectedSpace = .wallet
            selectedInstitutionKey = nil
            walletDisplayMode = .airlines
            selectedAirlineEntitlementId = createdPair.entitlement.id
            let detail = snapshot.summaryNote.isEmpty ? "已同步里程余额" : snapshot.summaryNote
            let suffix = deferBackgroundRefresh ? " · 后台同步中" : ""
            showToast("\(canonical)已连接\(suffix) · \(detail)")
            return (outcome, createdPair.entitlement.id)
        }

        // Roll back newly created records so failed onboarding never leaves an empty shell behind,
        // while keeping WebView cookies intact so the user can navigate to the mileage page and retry.
        try? walletRepo.rollbackFailedAirlineOnboarding(
            entitlementId: createdPair.entitlement.id,
            createdHoldingId: existingHoldingId == nil ? createdPair.holding.id : nil
        )
        await runtime.removeSavedAirlineCredentialOnly(entitlementId: createdPair.entitlement.id)
        await reloadAsync()
        return (outcome, nil)
    }

    /// Atomically clears local Keychain/WebKit login state and moves the paired airline membership
    /// and mileage account to trash (Decision D5).
    public func deleteAirlineAccount(entitlementId: String) async throws {
        guard let target = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应航司账户。")
        }
        let issuer = IssuerRegistry.canonicalName(for: target.issuer)
        if let runtime {
            await runtime.clearAirlineSession(entitlementId: entitlementId, issuerName: issuer)
            await runtime.deleteSavedAirlineLoginAccount(entitlementId: entitlementId)
        }
        _ = try walletRepo.deleteConnectedAirlineAccount(entitlementId: entitlementId, now: nextTimestamp())
        if selectedAirlineEntitlementId == entitlementId {
            selectedAirlineEntitlementId = nil
        }
        await reloadAsync()
        if selectedAirlineEntitlementId == nil {
            selectedAirlineEntitlementId = airlineAccounts(forInstitutionKey: nil).first?.id
        }
        showToast("已移除\(issuer)会员账户并清除登录态（30 天内可在回收站恢复）")
    }

    /// Auto-links held bank cards that earn miles for `issuer` (co-brand cards & mileage-earning privileges, Decision D5).
    public func linkedAirlineEarningCards(forIssuer issuer: String) -> [AirlineEarningCardSummary] {
        let canonical = IssuerRegistry.canonicalName(for: issuer)
        let canonicalKey = IssuerRegistry.canonicalKey(for: canonical)
        guard !canonicalKey.isEmpty else { return [] }

        let activeCards = holdings.filter { $0.active && $0.kind == .card }
        guard !activeCards.isEmpty else { return [] }
        let cardsByID = Dictionary(uniqueKeysWithValues: activeCards.map { ($0.id, $0) })

        func matchesAirlineText(_ raw: String) -> Bool {
            let text = raw.lowercased()
            switch canonicalKey {
            case "airchina":
                return text.contains("国航") || text.contains("凤凰知音") || text.contains("air china")
                    || text.contains("深航") || text.contains("深圳航空")
            case "ceair":
                return text.contains("东航") || text.contains("东方航空") || text.contains("东方万里行") || text.contains("ceair")
            case "csair":
                return text.contains("南航") || text.contains("南方航空") || text.contains("明珠") || text.contains("csair")
            case "juneyaoair":
                return text.contains("吉祥航空") || text.contains("吉祥里程") || text.contains("吉祥积分") || text.contains("如意俱乐部")
            case "hnair":
                return text.contains("海航") || text.contains("海南航空") || text.contains("金鹏")
            case "xiamenair":
                return text.contains("厦航") || text.contains("厦门航空") || text.contains("白鹭")
            case "shenzhenair":
                return text.contains("深航") || text.contains("深圳航空")
            case "sichuanair":
                return text.contains("川航") || text.contains("四川航空") || text.contains("金熊猫")
            case "springair":
                return text.contains("春秋航空") || text.contains("绿翼")
            case "cathaypacific":
                return text.contains("国泰") || text.contains("亚万") || text.contains("亚洲万里通") || text.contains("cathay")
            case "ana":
                return text.contains("全日空") || text.contains("ana里程") || text.contains("ana mileage")
            default:
                let presetProgram = AirlineMileageCatalog.preset(for: canonical)?.programName.lowercased() ?? ""
                return text.contains(canonical.lowercased()) || (!presetProgram.isEmpty && text.contains(presetProgram))
            }
        }

        var results: [AirlineEarningCardSummary] = []
        var matchedCardIDs = Set<String>()

        for ent in entitlements where ent.deletedAt == nil && ent.family != .pointsMilesAccount {
            guard !ent.linkedHoldingIds.isEmpty else { continue }
            let combined = "\(ent.title) \(ent.valueDisplay)"
            guard matchesAirlineText(combined) else { continue }
            let rateSummary: String
            if let first = ent.rewardMetadata.cardSpendNotice?.items.first {
                guard effectiveWalletEntitlement(ent).state == .available else { continue }
                rateSummary = "\(ent.title)\n\(first.text)"
            } else {
                rateSummary = ent.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? ent.title
            }
            for hid in ent.linkedHoldingIds {
                guard let card = cardsByID[hid] else { continue }
                matchedCardIDs.insert(card.id)
                let tail = card.last4.map { " ··\($0)" } ?? ""
                let bank = IssuerRegistry.canonicalName(for: card.institution)
                results.append(AirlineEarningCardSummary(
                    holding: card,
                    bankName: bank,
                    cardDisplayTitle: "\(card.name)\(tail)",
                    ruleTitle: ent.title,
                    rateSummary: rateSummary
                ))
            }
        }

        for card in activeCards where !matchedCardIDs.contains(card.id) {
            guard matchesAirlineText(card.name) else { continue }
            let tail = card.last4.map { " ··\($0)" } ?? ""
            let bank = IssuerRegistry.canonicalName(for: card.institution)
            results.append(AirlineEarningCardSummary(
                holding: card,
                bankName: bank,
                cardDisplayTitle: "\(card.name)\(tail)",
                ruleTitle: "联名信用卡",
                rateSummary: "航司联名卡"
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.bankName != rhs.bankName { return lhs.bankName < rhs.bankName }
            return lhs.cardDisplayTitle < rhs.cardDisplayTitle
        }
    }

    /// SMS-derived mileage expiry alerts superseded by a verified official account for `issuer` (Decision D6).
    public func supersededSMSMileageAlerts(forIssuer issuer: String) -> [EntitlementRecord] {
        let verifiedKeys = CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: entitlements)
        let targetKey = IssuerRegistry.canonicalKey(for: issuer)
        guard !targetKey.isEmpty, verifiedKeys.contains(targetKey) else { return [] }
        let matchedKeys: Set<String> = (targetKey == "airchina" || targetKey == "shenzhenair")
            ? ["airchina", "shenzhenair"]
            : [targetKey]
        return entitlements.filter { ent in
            CalendarPlanner.isSupersededSMSMileageExpiry(ent, verifiedAirlineKeys: verifiedKeys)
                && matchedKeys.contains(IssuerRegistry.canonicalKey(for: ent.issuer))
        }
    }

    public func recognizeManualInputWithAI(
        text: String,
        imageData: Data?,
        imageExtension: String = "png"
    ) async throws -> ManualAIRecognitionOutcome {
        guard let runtime else {
            throw WorkspaceWriteError.unsupportedOnDevice("当前为合成预览模式，未接入实机 AI 管线。")
        }
        let outcome = try await runtime.recognizeManualInput(
            text: text,
            imageData: imageData,
            imageExtension: imageExtension,
            notifyDataChanged: false
        )
        await reloadAsync()
        if let firstNew = outcome.discoveredOfferIds.first ?? outcome.mergedOfferIds.first {
            openOffer(id: firstNew, fromTitle: "AI 识别")
        }
        activeToast = WorkspaceToast(message: outcome.statusMessage)
        return outcome
    }

    public func generateRealAISummary(for offerId: String) async throws -> OfferRecord {
        guard let runtime else {
            throw WorkspaceWriteError.unsupportedOnDevice("当前为合成预览模式。")
        }
        let updated = try await runtime.generateOnDemandSummary(for: offerId, notifyDataChanged: false)
        applyUpdatedOffer(updated)
        activeToast = WorkspaceToast(message: "已生成本机 AI 总结")
        return updated
    }

    public func posterImageURL(for offer: OfferRecord) -> URL? {
        guard let store = runtime?.attachmentStore else { return nil }
        if let cached = cachedPosterURLByOfferID[offer.id] {
            return cached
        }
        var resolved: URL?
        for ref in offer.attachments {
            if store.exists(sha256: ref.sha256, ext: ref.ext) {
                resolved = store.fileURL(for: ref)
                break
            }
        }
        if cachedPosterURLByOfferID.count >= 256 {
            cachedPosterURLByOfferID.removeAll(keepingCapacity: true)
        }
        cachedPosterURLByOfferID[offer.id] = resolved
        return resolved
    }

    public func attachmentImageURL(forFilename filename: String) -> URL? {
        guard let store = runtime?.attachmentStore else { return nil }
        let parts = filename.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let ref = AttachmentRef(sha256: String(parts[0]), ext: String(parts[1]), role: .poster)
        return store.exists(sha256: ref.sha256, ext: ref.ext) ? store.fileURL(for: ref) : nil
    }

    public func hasSourceRecord(id: String) -> Bool {
        sourceRecord(id: id) != nil
    }

    public func sourceContext(
        forSourceId sourceId: String,
        beforeCount: Int = 6,
        afterCount: Int = 6
    ) -> SourceContextWindow? {
        guard !sourceId.isEmpty else { return nil }
        return try? sourceRepo.fetchSourceContext(
            sourceId: sourceId,
            beforeCount: beforeCount,
            afterCount: afterCount
        )
    }

    private static let maxCachedSourceRecords = 1024

    public func sourceRecord(id sourceId: String) -> SourceRecord? {
        guard !sourceId.isEmpty else { return nil }
        if let cached = cachedSourceRecordsByID[sourceId] {
            return cached
        }
        let fetched = try? sourceRepo.fetchSource(id: sourceId)
        if cachedSourceRecordsByID.count >= Self.maxCachedSourceRecords {
            cachedSourceRecordsByID.removeAll(keepingCapacity: false)
        }
        cachedSourceRecordsByID[sourceId] = fetched
        return fetched
    }

    /// Off-main-thread lookup for a single `SourceRecord`, populating the in-memory cache.
    public func sourceRecordAsync(id sourceId: String) async -> SourceRecord? {
        guard !sourceId.isEmpty else { return nil }
        if let cached = cachedSourceRecordsByID[sourceId] {
            return cached
        }
        let repo = sourceRepo
        let fetched = await Task.detached(priority: .userInitiated) {
            try? repo.fetchSource(id: sourceId)
        }.value
        if cachedSourceRecordsByID.count >= Self.maxCachedSourceRecords {
            cachedSourceRecordsByID.removeAll(keepingCapacity: false)
        }
        cachedSourceRecordsByID[sourceId] = fetched
        return fetched
    }

    /// Pure O(1) in-memory lookup with zero SQLite access on the main thread.
    public func cachedSourceRecords(ids: [String]) -> (cached: [String: SourceRecord], missingIDs: [String]) {
        var cached: [String: SourceRecord] = [:]
        var missing: [String] = []
        for id in ids where !id.isEmpty {
            if let entry = cachedSourceRecordsByID[id] {
                if let rec = entry { cached[id] = rec }
            } else {
                missing.append(id)
            }
        }
        return (cached, missing)
    }

    /// Fetches uncached `SourceRecord`s off the main thread and populates the in-memory cache.
    public func loadSourceRecordsAsync(ids: [String]) async -> [String: SourceRecord] {
        let initial = cachedSourceRecords(ids: ids)
        guard !initial.missingIDs.isEmpty else { return initial.cached }
        let repo = sourceRepo
        let missing = initial.missingIDs
        let fetched = await Task.detached(priority: .userInitiated) {
            (try? repo.fetchSources(ids: missing)) ?? [:]
        }.value
        if cachedSourceRecordsByID.count + missing.count >= Self.maxCachedSourceRecords {
            cachedSourceRecordsByID.removeAll(keepingCapacity: false)
        }
        var result = initial.cached
        for id in missing {
            let rec = fetched[id]
            cachedSourceRecordsByID[id] = rec
            if let rec { result[id] = rec }
        }
        return result
    }

    /// Prewarms evidence `SourceRecord`s for active offers off the main thread so first-click
    /// source chips in `OfferDetailView` render immediately with their final labels and no reflow.
    public func prewarmActiveOfferSourcesAsync() async {
        var seen = Set<String>()
        var ids: [String] = []
        let limit = Self.maxCachedSourceRecords / 2
        for offer in activeOffers {
            for ev in offer.evidence {
                let sid = ev.sourceId
                guard !sid.isEmpty, cachedSourceRecordsByID[sid] == nil, seen.insert(sid).inserted else { continue }
                ids.append(sid)
                if ids.count >= limit { break }
            }
            if ids.count >= limit { break }
        }
        guard !ids.isEmpty else { return }
        _ = await loadSourceRecordsAsync(ids: ids)
    }

    /// Batch-loads any uncached `SourceRecord`s in a single SQLite read and returns all matches.
    public func batchSourceRecords(ids: [String]) -> [String: SourceRecord] {
        var missing: [String] = []
        var result: [String: SourceRecord] = [:]
        for id in ids where !id.isEmpty {
            if let cached = cachedSourceRecordsByID[id] {
                if let rec = cached { result[id] = rec }
            } else {
                missing.append(id)
            }
        }
        if !missing.isEmpty {
            let fetched = (try? sourceRepo.fetchSources(ids: missing)) ?? [:]
            if cachedSourceRecordsByID.count + missing.count >= Self.maxCachedSourceRecords {
                cachedSourceRecordsByID.removeAll(keepingCapacity: false)
            }
            for id in missing {
                let rec = fetched[id]
                cachedSourceRecordsByID[id] = rec
                if let rec { result[id] = rec }
            }
        }
        return result
    }

    public func sidebarBadgeCount(for space: PrimarySpace) -> Int {
        if space == .wallet { return 0 }
        let rev = revision
        let today = referenceDate
        if let cached = cachedSidebarBadgeCounts, cached.revision == rev, cached.refDay == today,
           let count = cached.counts[space] {
            return count
        }
        var counts = (cachedSidebarBadgeCounts?.revision == rev && cachedSidebarBadgeCounts?.refDay == today)
            ? (cachedSidebarBadgeCounts?.counts ?? [:])
            : [:]
        let computed: Int
        switch space {
        case .discovery:
            let hits = searchEngine.search(
                query: "",
                tokens: [],
                scope: .discovery,
                holdings: holdings,
                catalogInitialized: userProfile.catalogInitialized,
                includeIneligible: false,
                ignoredSeriesKeys: Set(userProfile.ignoredSeriesKeys),
                now: previewInstant
            )
            computed = hits.reduce(into: 0) { count, hit in
                if !hit.offer.isCardApplyOrNewMember { count += 1 }
            }
        case .cardApply:
            let hits = searchEngine.search(
                query: "",
                tokens: [],
                scope: .discovery,
                holdings: holdings,
                catalogInitialized: userProfile.catalogInitialized,
                includeIneligible: true,
                ignoredSeriesKeys: Set(userProfile.ignoredSeriesKeys),
                now: previewInstant
            )
            computed = hits.reduce(into: 0) { count, hit in
                if hit.offer.isCardApplyOrNewMember { count += 1 }
            }
        case .tracking:
            computed = cachedAllTrackedRowsSnapshot().rows.filter { !$0.isStopped && !$0.isHistoryOnly }.count
        case .wallet:
            computed = 0
        case .benefits:
            computed = benefitStatusCount(.current, institutionKey: "")
        }
        counts[space] = computed
        cachedSidebarBadgeCounts = (rev, today, counts)
        return computed
    }

    public func sidebarCardCountBadge(forInstitutionKey key: String) -> String? {
        if key == WorkspacePaymentGrouping.otherPaymentPlatformKey {
            let rev = revision
            let today = referenceDate
            if let cached = cachedOtherPayBadge, cached.revision == rev, cached.refDay == today {
                return cached.value
            }
            let count = discoveryOffers(scope: .discovery, institutionKey: key, includeIneligible: false, searchQuery: "").count
            let val = count > 0 ? "\(count)" : nil
            cachedOtherPayBadge = (rev, today, val)
            return val
        }
        if key == WorkspaceBankGrouping.otherBankKey {
            let rev = revision
            let today = referenceDate
            if let cached = cachedOtherBankBadge, cached.revision == rev, cached.refDay == today {
                return cached.value
            }
            let count = discoveryOffers(scope: .discovery, institutionKey: key, includeIneligible: false, searchQuery: "").count
            let val = count > 0 ? "\(count)" : nil
            cachedOtherBankBadge = (rev, today, val)
            return val
        }
        let cardCount = holdings.filter {
            $0.active && $0.kind == .card && IssuerRegistry.canonicalKey(for: $0.institution) == key
        }.count
        return cardCount > 1 ? "\(cardCount) 张" : nil
    }

    public func trackingPhaseCounts() -> [TrackingPhaseFilter: Int] {
        let all = allTrackedCampaignRows(institutionKey: selectedInstitutionKey, includeStopped: true)
        var counts: [TrackingPhaseFilter: Int] = [:]
        for phase in TrackingPhaseFilter.allCases {
            counts[phase] = all.filter { $0.phases.contains(phase) }.count
        }
        return counts
    }

    public func isWxDBSource(id sourceId: String) -> Bool {
        guard !sourceId.isEmpty,
              let source = sourceRecord(id: sourceId) else {
            return false
        }
        return isWxDBSource(source)
    }

    public func isWxDBSource(_ source: SourceRecord) -> Bool {
        if let runtime {
            guard runtime.wxDBPreferences.resolvedConfig(apiToken: nil) != nil else {
                return false
            }
        }
        return WxDBAdapter.roomId(fromStreamKey: source.streamKey) != nil
    }

    public func openWxDBContextInBrowser(sourceId: String) async {
        guard !sourceId.isEmpty, let runtime else {
            showToast("无法打开 wx-db 原上下文链接，请检查 wx-db 服务配置")
            return
        }
        let source: SourceRecord?
        if let cached = cachedSourceRecordsByID[sourceId] {
            source = cached
        } else {
            let repo = sourceRepo
            source = await Task.detached(priority: .userInitiated) {
                try? repo.fetchSource(id: sourceId)
            }.value
            cachedSourceRecordsByID[sourceId] = source
        }
        guard let source,
              let url = await runtime.resolveWxDBContextURL(for: source) else {
            showToast("无法打开 wx-db 原上下文链接，请检查 wx-db 服务配置")
            return
        }
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }

    public func exportFlaggedErrorsToFile(channel: ConsumedSourceChannel? = nil) {
        let counts = flaggedErrorCounts()
        let hasFlagged: Bool = switch channel {
        case .sms: counts.sms > 0
        case .wechat: counts.wechat > 0
        case .manualImport, nil: counts.total > 0
        }
        guard hasFlagged else {
            activeToast = WorkspaceToast(message: "暂无已标记错例可导出")
            return
        }
        let suffix = channel?.rawValue ?? "all"
        let filename = "rewards-filter-errors-\(suffix)-\(referenceDate.isoString).jsonl"
        guard let destURL = MacEngineRuntime.pickSaveURLWithPanel(suggestedFilename: filename, fileExtension: "jsonl") else {
            return
        }
        let repo = self.sourceRepo
        Task { @MainActor [weak self] in
            do {
                let wrote = try await Task.detached(priority: .userInitiated) {
                    let jsonl = try repo.exportFlaggedErrorCasesJSONL(channel: channel)
                    guard !jsonl.isEmpty else { return false }
                    try jsonl.write(to: destURL, atomically: true, encoding: .utf8)
                    return true
                }.value
                self?.showToast(wrote ? "已导出至 \(destURL.lastPathComponent)" : "暂无已标记错例可导出")
            } catch {
                self?.showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    public func exportLibraryToFile(asJSON: Bool) {
        let ext = asJSON ? "json" : "md"
        let filename = "rewards-filter-export-\(referenceDate.isoString).\(ext)"
        guard let destURL = MacEngineRuntime.pickSaveURLWithPanel(suggestedFilename: filename, fileExtension: ext) else {
            return
        }
        let db = self.container
        let now = nextTimestamp()
        Task { @MainActor [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let payload = asJSON
                        ? try LibraryExporter.exportJSON(container: db, now: now)
                        : try LibraryExporter.exportMarkdown(container: db, now: now)
                    try payload.write(to: destURL, atomically: true, encoding: .utf8)
                }.value
                self?.showToast("已导出至 \(destURL.lastPathComponent)")
            } catch {
                self?.showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    public func handleNotificationRoute(targetRecordID: String) {
        guard !targetRecordID.isEmpty else { return }
        if offers.contains(where: { $0.id == targetRecordID && $0.deletedAt == nil }) {
            if activeParticipation(for: targetRecordID)?.trackingEnabled == true {
                openTrackedOffer(id: targetRecordID, fromTitle: "系统提醒")
            } else {
                openOffer(id: targetRecordID, fromTitle: "系统提醒")
            }
        } else if entitlements.contains(where: { $0.id == targetRecordID && $0.deletedAt == nil }) {
            openEntitlement(id: targetRecordID, fromTitle: "系统提醒")
        } else if holdings.contains(where: { $0.id == targetRecordID && $0.active }) {
            openHolding(id: targetRecordID, fromTitle: "系统提醒")
        }
    }

    /// Coalesces rapid local edits into a single debounced notification reconcile (avoids concurrent UNUserNotificationCenter races).
    public func scheduleNotificationReconcile() {
        guard runtime != nil else { return }
        if notificationReconcileTask != nil {
            needsAnotherNotificationReconcile = true
            return
        }
        notificationReconcileTask = Task { @MainActor [weak self] in
            defer { self?.notificationReconcileTask = nil }
            while let self, let runtime = self.runtime {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { break }
                // Coalesce writes during the delay; only writes during the actual reconcile need another pass.
                self.needsAnotherNotificationReconcile = false
                await runtime.reconcileNotifications()
                if !self.needsAnotherNotificationReconcile { break }
            }
        }
    }

    public func requeueOfferSources(offerId: String) {
        guard let offer = offers.first(where: { $0.id == offerId }) else { return }
        let ids = Array(Set(offer.sourceIds + offer.evidence.map(\.sourceId)))
        let count = (try? sourceRepo.requeueSourcesForReanalysis(ids: ids, now: nextTimestamp())) ?? 0
        scheduleAsyncStatsRefresh()
        if count > 0 {
            sourcesStateVersion += 1
            if let runtime {
                runtime.markPendingQueueDirty()
                Task { await runtime.processPendingQueue() }
            }
        }
        activeToast = WorkspaceToast(message: count > 0 ? "已将 \(count) 条原始来源加入重分析队列" : "已排队重新分析当前活动")
    }

    public func requeueSourcesInDateRange(from startDate: Date, to endDate: Date) throws -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: end)!
        let matching = try sourceRepo.fetchSources(
            from: ISO8601Timestamp.string(from: start),
            to: ISO8601Timestamp.string(from: nextDay)
        )
        let ids = matching.compactMap { source in
            ISO8601Timestamp.date(from: source.receivedAt) == nextDay ? nil : source.id
        }
        let count = try sourceRepo.requeueSourcesForReanalysis(ids: ids, now: nextTimestamp())
        scheduleAsyncStatsRefresh()
        if count > 0 {
            sourcesStateVersion += 1
            if let runtime {
                runtime.markPendingQueueDirty()
                Task { await runtime.processPendingQueue() }
            }
        }
        return count
    }

    /// Requeues sources in a date range off `@MainActor` so large range queries never block the UI thread.
    public func requeueSourcesInDateRangeAsync(from startDate: Date, to endDate: Date) async throws -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: end)!
        let startISO = ISO8601Timestamp.string(from: start)
        let nextDayISO = ISO8601Timestamp.string(from: nextDay)
        let repo = sourceRepo
        let stamp = nextTimestamp()
        let count = try await Task.detached(priority: .userInitiated) {
            let matching = try repo.fetchSources(from: startISO, to: nextDayISO)
            let ids = matching.compactMap { source in
                ISO8601Timestamp.date(from: source.receivedAt) == nextDay ? nil : source.id
            }
            return try repo.requeueSourcesForReanalysis(ids: ids, now: stamp)
        }.value
        scheduleAsyncStatsRefresh()
        if count > 0 {
            sourcesStateVersion += 1
            if let runtime {
                runtime.markPendingQueueDirty()
                Task { await runtime.processPendingQueue() }
            }
        }
        return count
    }

    public func updateNotificationSettings(quietStartHour: Int, quietEndHour: Int, daytimeReminderHour: Int) {
        if let updated = try? walletRepo.updateUserProfile(
            quietStartHour: quietStartHour,
            quietEndHour: quietEndHour,
            daytimeReminderHour: daytimeReminderHour,
            now: nextTimestamp()
        ) {
            applyUpdatedUserProfile(updated)
        }
        activeToast = WorkspaceToast(message: "已更新提醒与免打扰设置")
    }

    public func setCatalogInitialized(_ initialized: Bool) {
        if let updated = try? walletRepo.updateUserProfile(catalogInitialized: initialized, now: nextTimestamp()) {
            applyUpdatedUserProfile(updated)
        }
        activeToast = WorkspaceToast(message: initialized ? "已标记初始持卡录入完成" : "已切换为未完成持卡录入")
    }

    // MARK: - AI Recognition Pipeline Intake

    public func sampleDraft(for kind: AIRecognitionSampleKind) -> AIRecognitionDraft {
        switch kind {
        case .text:
            return AIRecognitionDraft(
                text: "【招商银行】经典白金卡岁末餐饮特惠：即日起至 12 月 28 日，每周六在指定合作餐厅单笔实付满 150 元立减 30 元，活动期每人限享 2 次。",
                imageData: nil,
                imageName: nil,
                sampleKind: .text
            )
        case .poster:
            return AIRecognitionDraft(
                text: "海报 OCR 摘录：交通银行最红星期五 · 超市返现升级，每周五 10:00 买单吧报名，满 200 返 10% 最高 30 元（至 12/31）。",
                imageData: nil,
                imageName: "bocom-friday-poster.png",
                sampleKind: .poster
            )
        case .card:
            return AIRecognitionDraft(
                text: "银行卡管理页截图：招商银行 · 自由人生白金卡 · 银联信用卡 · 尾号 7419（上海）",
                imageData: nil,
                imageName: "cmb-card-screenshot.png",
                sampleKind: .card
            )
        }
    }

    public func runAIRecognition(
        text: String,
        imageData: Data?,
        imageName: String?,
        sampleKind: AIRecognitionSampleKind? = nil
    ) -> AIRecognitionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = "\(trimmed) \(imageName ?? "")".lowercased()
        let isCard = sampleKind == .card
            || lowered.contains("尾号")
            || lowered.contains("卡截图")
            || lowered.contains("card-screenshot")
            || (lowered.contains("白金卡") && !lowered.contains("满") && !lowered.contains("返") && !lowered.contains("减"))

        let steps = [
            "JointGate · d3-flash-oQ4e",
            (imageData != nil || imageName != nil) ? "Vision / Discover · Qwen3.5-4B-8bit" : "Discover · Qwen3.5-4B-8bit",
            "Match · 查重与归属",
        ]

        let detectedIssuerKey = detectIssuerKey(in: lowered) ?? "cmb"

        if isCard {
            let last4 = extractLast4(from: trimmed) ?? "7419"
            let cardName = trimmed.contains("自由人生") ? "自由人生白金卡"
                : trimmed.contains("经典白") ? "经典白金卡"
                : "白金信用卡"
            let network: CardNetwork = lowered.contains("visa") ? .visa
                : lowered.contains("master") || lowered.contains("万事达") ? .mastercard
                : lowered.contains("amex") || lowered.contains("运通") ? .amex
                : .unionpay
            let existing = holdings.first {
                IssuerRegistry.canonicalKey(for: $0.institution) == detectedIssuerKey
                    && (($0.last4 == last4 && !last4.isEmpty) || $0.name == cardName)
            }
            let dedup: AIRecognitionDedupStatus = existing.map { .existingCard(holdingId: $0.id, name: $0.name) } ?? .new
            return AIRecognitionResult(
                steps: steps,
                kind: .card,
                dedupStatus: dedup,
                issuerKey: detectedIssuerKey,
                cardName: cardName,
                cardNetwork: network,
                cardType: .credit,
                cardTier: .platinum,
                cardLast4: last4,
                note: existing != nil ? "已命中卡包中相同卡片" : "已从本地视觉管线提取卡种与尾号",
                rawText: trimmed
            )
        }

        // Offer extraction & dedup against active, trashed, and dismissed offers
        let title: String
        let benefit: String
        let category: OfferCategory
        let deadline: String
        let cond: String

        if lowered.contains("最红星期五") || sampleKind == .poster {
            title = "最红星期五 · 超市返现"
            benefit = "满 ¥200 返 10%，最高 ¥30"
            category = .timedDrop
            deadline = "2026-12-31"
            cond = "每周五 10:00 报名 · 指定线下超市"
        } else if lowered.contains("餐饮") || sampleKind == .text {
            title = "岁末餐饮特惠"
            benefit = "餐饮满 ¥150 减 ¥30"
            category = .directDiscount
            deadline = "2026-12-28"
            cond = "每周六 · 经典白金卡 · 限 2 次"
        } else {
            let firstLine = trimmed.split(separator: "\n").first.map(String.init) ?? "新识别优惠活动"
            title = String(firstLine.prefix(24))
            benefit = extractBenefitSnippet(from: trimmed) ?? "待核对优惠幅度"
            category = lowered.contains("抢") || lowered.contains("10:00") ? .timedDrop
                : lowered.contains("里程") || lowered.contains("积分") ? .pointsBonus
                : lowered.contains("达标") || lowered.contains("笔") ? .taskCampaign
                : .directDiscount
            deadline = "2026-12-31"
            cond = "由本机 AI 管线提取，入库前可修改"
        }

        let issuerName = IssuerRegistry.allIssuers.first(where: { $0.key == detectedIssuerKey })?.canonicalName ?? "招商银行"
        let dedup = detectOfferDedupStatus(
            issuer: issuerName,
            title: title,
            benefit: benefit,
            category: category,
            deadline: deadline,
            path: cond,
            rawText: trimmed
        )

        return AIRecognitionResult(
            steps: steps,
            kind: .offer,
            dedupStatus: dedup,
            issuerKey: detectedIssuerKey,
            title: title,
            benefit: benefit,
            category: category,
            deadline: deadline,
            conditionSummary: cond,
            note: (imageData != nil || imageName != nil) ? "图文联合提取 · 仅本机运行" : "文本管线提取 · 仅本机运行",
            rawText: trimmed
        )
    }

    @discardableResult
    public func commitAIRecognitionResult(_ result: AIRecognitionResult) throws -> TargetedUndoToken? {
        let issuerName = IssuerRegistry.allIssuers.first(where: { $0.key == result.issuerKey })?.canonicalName ?? "招商银行"
        let now = nextTimestamp()

        switch result.kind {
        case .card:
            if case .existingCard(let holdingId, _) = result.dedupStatus {
                selectedSpace = .wallet
                selectedInstitutionKey = nil
                if let firstRow = walletCardGroups(statusFilter: nil, institutionKey: nil)
                    .first(where: { $0.id == holdingId })?.rows.first {
                    selectedWalletRowId = firstRow.id
                }
                return nil
            }
            let saved = try createManualHolding(
                kind: .card,
                institution: issuerName,
                name: result.cardName.isEmpty ? "新识别卡片" : result.cardName,
                network: result.cardNetwork,
                tier: result.cardTier,
                cardType: result.cardType,
                last4: result.cardLast4,
                region: nil
            )
            let token = TargetedUndoToken(kind: .aiCommitHolding(holdingId: saved.id))
            activeToast = WorkspaceToast(message: "AI 识别已录入卡片「\(saved.name)」", undoToken: token)
            return token

        case .offer:
            if case .merge(let existingId, let existingTitle) = result.dedupStatus {
                let srcId = "src-ai-\(UUID().uuidString.prefix(8))"
                _ = try? sourceRepo.captureSource(
                    SourceRecord(
                        id: srcId,
                        kind: .manual,
                        streamKey: "manual:ai-intake",
                        senderId: "本机 AI 识别",
                        receivedAt: now,
                        discoverStatus: .done,
                        factStatus: .done,
                        rawText: result.rawText.isEmpty ? "\(result.title)：\(result.benefit)" : result.rawText
                    ),
                    now: now
                )
                let ev = OfferEvidence(
                    sourceId: srcId,
                    blockId: "B1",
                    kind: .official,
                    note: result.rawText.isEmpty ? "\(result.title)：\(result.benefit)" : result.rawText,
                    observedAt: now
                )
                _ = try offerRepo.appendOfferEvidence(offerId: existingId, evidence: [ev], now: now)
                reload()
                selectedSpace = .discovery
                selectedInstitutionKey = nil
                selectedOfferId = existingId
                activeToast = WorkspaceToast(message: "已将新来源合并到「\(existingTitle)」")
                return nil
            }

            let srcId = "src-ai-\(UUID().uuidString.prefix(8))"
            _ = try? sourceRepo.captureSource(
                SourceRecord(
                    id: srcId,
                    kind: .manual,
                    streamKey: "manual:ai-intake",
                    senderId: "本机 AI 识别",
                    receivedAt: now,
                    discoverStatus: .done,
                    factStatus: .done,
                    rawText: result.rawText.isEmpty ? "\(result.title)：\(result.benefit)" : result.rawText
                ),
                now: now
            )
            let offer = OfferRecord(
                issuer: issuerName,
                title: result.title.isEmpty ? "新识别活动" : result.title,
                benefit: result.benefit.isEmpty ? "待核对优惠" : result.benefit,
                category: result.category,
                deadline: result.deadline.nilIfEmpty,
                path: result.conditionSummary.nilIfEmpty,
                evidence: [
                    OfferEvidence(
                        sourceId: srcId,
                        blockId: "B1",
                        kind: .official,
                        note: result.rawText.isEmpty ? "\(result.title)：\(result.benefit)" : result.rawText,
                        observedAt: now
                    )
                ],
                sourceIds: [srcId],
                publishedAt: now,
                createdAt: now,
                isManual: true
            )
            let inserted = try offerRepo.insertOffer(offer)
            reload()
            selectedSpace = .discovery
            selectedInstitutionKey = nil
            discoveryScope = .discovery
            selectedOfferId = inserted.id
            let token = TargetedUndoToken(kind: .aiCommitOffer(offerId: inserted.id, wasNew: true))
            activeToast = WorkspaceToast(message: "AI 识别已入库「\(inserted.title)」", undoToken: token)
            return token
        }
    }

    // MARK: - Pending Receipt Confirmation (Real Kernel)

    @discardableResult
    public func confirmReceipt(receiptId: String, choice: ReceiptConfirmationChoice) throws -> TargetedUndoToken? {
        guard let (source, pending) = locatePendingFact(id: receiptId) else {
            throw WorkspaceWriteError.staleState("这条回执已处理。")
        }

        let now = nextTimestamp()
        let effect: ReceiptAppliedEffect
        let message: String

        switch choice {
        case .ignore:
            do {
                if pending.isAmbiguousEntitlementPoolReceipt {
                    try sourceRepo.receipts.dismissEntitlementReceipt(sourceId: source.id, pendingFactId: receiptId, now: now)
                    reload()
                    activeToast = WorkspaceToast(message: "已忽略该回执")
                    return nil
                } else {
                    effect = .ignoredCampaignFact(try sourceRepo.receipts.dismissCampaignFact(
                        sourceId: source.id, pending: pending, now: now))
                }
            } catch { throw mapCoreError(error, defaultMessage: "这条回执已处理。") }
            message = "已忽略该回执"

        case .bindOffer(let offerId, let period, let holdingID, let slot, let cycle):
            return try confirmCampaignReceipt(source: source, pending: pending, offerId: offerId, period: period,
                holdingID: holdingID, slot: slot, verifiedEnrollmentCycle: cycle, now: now)
        case .matchVoucher(let id):
            guard let unit = entitlements.first(where: { $0.id == id }) else { throw WorkspaceWriteError.recordNotFound("券已移除。") }
            defer { reload() }
            try sourceRepo.confirmVoucherMatch(pending, basedOn: unit, now: now)
            activeToast = WorkspaceToast(message: "已关联原有券，使用状态不变")
            return nil
        case .applySharedPoolUsage(let entitlementId):
            let isCheckpoint = pending.fact.category == .balanceCheckpoint
            let result: ReceiptMutationResult
            do {
                result = try sourceRepo.receipts.confirmEntitlementReceipt(
                    sourceId: source.id, pendingFactId: receiptId, targetEntitlementId: entitlementId, now: now
                )
            } catch {
                reload()
                throw mapCoreError(error, defaultMessage: isCheckpoint ? "回执余额更新失败。" : "回执核销失败。")
            }
            guard let handle = result.undoHandle else { throw WorkspaceWriteError.staleState("这条回执已处理。") }
            effect = .appliedSharedPoolUsage(handle: handle)
            let remainder = result.remainingBalance?.formattedString ?? "0"
            message = isCheckpoint
                ? "已确认共享池余额更新，当前剩余 \(remainder)"
                : "已确认共享池核销，剩余 \(remainder)"
        }

        reload()
        let token = TargetedUndoToken(kind: .receiptConfirmation(effect))
        activeToast = WorkspaceToast(message: message, undoToken: token)
        return token
    }

    func candidateCards(for item: PendingFactItem) -> [HoldingRecord] {
        let issuer = IssuerRegistry.canonicalName(for: item.fact.issuer)
        let suffix = item.fact.cardLast4?.filter(\.isNumber)
        return holdings.filter { card in
            card.kind == .card && (item.candidateHoldingIds.contains(card.id) || card.canonicalInstitution == issuer)
                && (suffix == nil || (suffix?.count == 4 && card.last4?.filter(\.isNumber) == suffix))
        }
    }

    /// Use the same card scope for the cycle picker and the confirmation snapshot.
    func receiptScope(offerId: String, periodKey: String, holdingID: String?, for item: PendingFactItem)
        -> (existing: ParticipationRecord?, needsCard: Bool) {
        let matches = participations.filter { $0.offerId == offerId && $0.periodKey == periodKey }
        let cards = candidateCards(for: item)
        if let holdingID {
            guard cards.contains(where: { $0.id == holdingID }) else { return (nil, true) }
            return (matches.first { $0.subjectHoldingId == holdingID }, false)
        }
        guard item.fact.cardLast4 == nil, matches.count <= 1 else { return (nil, true) }
        if let bound = matches.first?.subjectHoldingId, cards.count != 1 || cards.first?.id != bound {
            return (nil, true)
        }
        return (matches.first, false)
    }

    /// Mac-only campaign receipt confirmation that can atomically persist a newly verified signup cycle.
    private func confirmCampaignReceipt(
        source: SourceRecord, pending: PendingFactItem, offerId: String, period: String?,
        holdingID chosenHolding: String?, slot: String?, verifiedEnrollmentCycle: EnrollmentCycle?, now: String
    ) throws -> TargetedUndoToken? {
        guard pending.candidateOfferIds.contains(offerId),
              let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("所选活动不可用。")
        }

        let category = pending.fact.category
        let trimmedChosen = period?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitChosen = trimmedChosen?.isEmpty == false ? trimmedChosen : nil
        let resolution = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: pending.fact.period,
            manualInput: explicitChosen,
            for: offer,
            selectedCycle: verifiedEnrollmentCycle,
            hasExistingParticipation: false,
            category: category
        )
        guard let periodKey = explicitChosen ?? resolution.effectivePeriod else {
            if resolution.needsCycleVerification && verifiedEnrollmentCycle == nil {
                throw WorkspaceWriteError.staleState("请先核实活动报名周期并填写匹配期次。")
            }
            throw WorkspaceWriteError.staleState("请先核对回执期次。")
        }

        holdings = try walletRepo.fetchHoldings()
        participations = try walletRepo.fetchParticipations()
        let scope = receiptScope(offerId: offerId, periodKey: periodKey, holdingID: chosenHolding, for: pending)
        guard !scope.needsCard else { throw WorkspaceWriteError.staleState("请先核对回执对应的卡片。") }
        let existing = scope.existing
        let holdingID = chosenHolding ?? existing?.subjectHoldingId
        let effect: ReceiptAppliedEffect

        do {
            if category != .enrollment {
                _ = try sourceRepo.confirmPendingCampaignFact(
                    sourceId: source.id, pending: pending, offer: offer,
                    periodKey: periodKey, holdingID: holdingID, basedOn: existing, now: now
                )
                reload()
                activeToast = WorkspaceToast(message: "已将回执归属到「\(offer.title)」")
                return nil
            }
            let undo = try sourceRepo.confirmPendingEnrollment(
                sourceId: source.id, pending: pending, offer: offer, periodKey: periodKey,
                holdingID: holdingID, slot: slot, basedOn: existing,
                verifiedEnrollmentCycle: verifiedEnrollmentCycle, now: now
            )
            effect = .boundOffer(undo)
        } catch WriteConflict.stale("period") {
            if resolution.needsCycleVerification && verifiedEnrollmentCycle == nil && existing == nil {
                throw WorkspaceWriteError.staleState("活动仅标有营销周期文案，请先在 Mac 核实真实报名周期。")
            }
            throw WorkspaceWriteError.staleState("回执期次与活动报名周期或截止日期不符。")
        } catch {
            reload()
            throw mapCoreError(error, defaultMessage: "回执归属失败。")
        }

        reload()
        let token = TargetedUndoToken(kind: .receiptConfirmation(effect))
        activeToast = WorkspaceToast(message: "已将回执归属到「\(offer.title)」", undoToken: token)
        return token
    }

    // MARK: - Targeted Undo

    @discardableResult
    public func performUndo(_ token: TargetedUndoToken) -> Bool {
        guard !consumedUndoIds.contains(token.id) else { return false }
        let now = nextTimestamp()
        let reverted: Bool

        switch token.kind {
        case .favoriteToggle(let offerId, let previousValue):
            guard offers.contains(where: { $0.id == offerId && $0.deletedAt == nil }) else { return false }
            reverted = (try? offerRepo.setFavorite(offerId: offerId, isFavorite: previousValue, now: now)) != nil

        case .trackingToggle(let offerId, let periodKey, let holdingId, let existedBefore, let prevEnabled, let prevReminder):
            if prevEnabled {
                reverted = (try? walletRepo.enableTrackingAndReminders(
                    offerId: offerId, periodKey: periodKey, subjectHoldingId: holdingId, reminderLevel: prevReminder, now: now
                )) != nil
            } else {
                if !existedBefore,
                   let current = activeParticipation(for: offerId),
                   offers.first(where: { $0.id == offerId })?.planningRules?.enrollmentMode == .manual,
                   current.enrollmentState == .enrolled || current.occurrenceStates.values.contains(where: { $0.status == .enrolled }) {
                    activeToast = WorkspaceToast(message: "已有已确认报名记录，保留当前跟踪", undoToken: nil)
                    return false
                }
                reverted = (try? walletRepo.stopTracking(offerId: offerId, now: now)) != nil
            }

        case .occurrenceConfirmation(let identity, let previousEnrollmentState):
            guard let current = participations.first(where: { $0.id == identity.participationID }),
                  current.enrollmentState == previousEnrollmentState else { return false }
            reverted = (try? walletRepo.changeOccurrence(identity, to: .notEnrolled, basedOn: current, now: now)) != nil

        case .entitlementUse(let entitlementId, let logEntryId):
            guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }),
                  item.logs.contains(where: { $0.id == logEntryId && $0.deletedAt == nil }) else { return false }
            reverted = (try? walletRepo.softDeleteEntitlementLog(entitlementId: entitlementId, logId: logEntryId, now: now)) != nil

        case .receiptConfirmation(let appliedEffect):
            reverted = undoReceiptEffect(effect: appliedEffect, now: now)

        case .offerDismissal(let offerId, let previousDismissed):
            reverted = (try? offerRepo.setDismissed(offerId: offerId, dismissed: previousDismissed, now: now)) != nil

        case .seriesIgnore(let seriesKey):
            reverted = (try? walletRepo.unignoreSeries(key: seriesKey, now: now)) != nil

        case .offerSoftDelete(_, let undo):
            reverted = (try? offerRepo.performUndo(undo)) != nil

        case .entitlementSoftDelete(let entitlementId):
            reverted = (try? walletRepo.restoreEntitlement(id: entitlementId, now: now)) != nil

        case .aiCommitOffer(let offerId, let wasNew):
            guard wasNew else { return false }
            reverted = (try? offerRepo.purgeOffer(offerId: offerId, attachmentStore: runtime?.attachmentStore)) != nil

        case .aiCommitHolding(let holdingId):
            reverted = (try? walletRepo.deleteHolding(id: holdingId, now: now)) != nil

        case .sourceErrorFlag(let sourceId, let hadFlag, let prevCategory, let prevNote):
            if hadFlag, let prevCategory {
                reverted = (try? sourceRepo.flagSourceError(id: sourceId, category: prevCategory, note: prevNote, now: now)) != nil
            } else {
                reverted = (try? sourceRepo.clearSourceError(id: sourceId, now: now)) != nil
            }
            if reverted {
                cachedSourceRecordsByID.removeValue(forKey: sourceId)
                sourcesStateVersion += 1
                refreshSourceHealthStats()
            }

        case .manualProgress(let participationId, let snapshotId, let clearedAchievementIds):
            reverted = (try? walletRepo.softDeleteProgressSnapshot(
                participationId: participationId,
                snapshotId: snapshotId,
                restoreSnapshotIds: clearedAchievementIds,
                asOf: referenceDate,
                now: now
            )) != nil
        }

        if reverted {
            reload()
            scheduleNotificationReconcile()
            if consumedUndoIds.count >= 256 {
                consumedUndoIds.removeAll(keepingCapacity: false)
            }
            consumedUndoIds.insert(token.id)
            activeToast = WorkspaceToast(message: "已撤销刚才的操作", undoToken: nil)
        }
        return reverted
    }

    public func undoActiveToastIfAvailable() {
        if let token = activeToast?.undoToken {
            _ = performUndo(token)
        }
    }

    public func dismissToast() { activeToast = nil }

    public func resetSyntheticLibrary() {
        guard let resetHandler else { return }
        (container, offerRepo, walletRepo, sourceRepo) = resetHandler()
        travelRepo = TravelBenefitRepository(container: container)
        consumedUndoIds = []
        mutationSequence = 0
        newArrivalSequence = 0
        pendingNewArrivalOfferId = nil
        pendingNewArrivalCount = 0
        isRecognitionPaused = false
        navigationBackStack = []
        selectedSpace = .discovery
        selectedInstitutionKey = nil
        institutionSpace = .discovery
        discoveryScope = .discovery
        endGlobalSearch()
        resetDiscoveryFilters()
        selectedTrackingPhases = []
        selectedWalletStatus = .current
        walletTodoOnly = false
        walletIncompleteTasksOnly = false
        walletRepaymentMode = false
        walletUnwaivedAnnualFeeOnly = false
        benefitsDisplayMode = .byStatus
        travelLookupQuery = ""
        travelLookupIssuerKey = nil
        travelLookupStationKind = nil
        selectedTravelEntryId = nil
        selectedOfferId = defaultSelection.offerId
        selectTrackingDetail(defaultSelection.trackedOfferId)
        selectedWalletRowId = defaultSelection.walletRowId
        selectedBenefitRowId = nil
        reload()
        populateInitialSelectionsIfNeeded()
        activeToast = WorkspaceToast(message: "已重置为初始合成示例数据")
    }

    // MARK: - Private Helpers

    private nonisolated static let logger = Logger(
        subsystem: "dev.moooyo.rewardsfilter",
        category: "WorkspaceStore"
    )

    private nonisolated static func loadReloadSnapshot(
        walletRepo: WalletRepository,
        instant: Date,
        includeSourceStats: Bool,
        todayRange: (startISO: String, endISO: String)
    ) -> WalletRepository.WorkspaceReloadSnapshot? {
        do {
            try walletRepo.prepareMonthlyCardPeriods(at: instant)
        } catch {
            logger.error("Monthly card period refresh failed: \(String(describing: error), privacy: .private)")
        }
        do {
            return try walletRepo.fetchWorkspaceReloadSnapshot(
                includeSourceStats: includeSourceStats,
                todayRange: todayRange
            )
        } catch {
            logger.error("Failed to load workspace reload snapshot: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func invalidateDerivedCaches(clearOfferAttachmentCache: Bool = false) {
        cachedGlobalSearch = nil
        cachedPendingProjection = nil
        cachedInstitutionGroups = nil
        cachedFoldedOtherBankKeys = nil
        cachedSidebarBadgeCounts = nil
        cachedOtherPayBadge = nil
        cachedOtherBankBadge = nil
        cachedAllTrackedRows = nil
        cachedCalendarEvents = nil
        cachedOfferTitlesByID = nil
        cachedOffersByID = nil
        cachedOfferDetail = nil
        cachedEntitlementDetail = nil
        cachedSeriesDisplayNames = nil
        cachedActiveParticipationByOfferID = nil
        cachedEntitlementsByLinkedOfferID = nil
        cachedFilteredDiscovery.removeAll(keepingCapacity: true)
        cachedGroupedDiscovery.removeAll(keepingCapacity: true)
        cachedFlatDiscoveryRows.removeAll(keepingCapacity: true)
        cachedWalletCardGroups = nil
        cachedBenefitIssuerGroups = nil
        cachedWalletExpiryBuckets = nil
        cachedAirlineAccounts = nil
        cachedDedupCandidates = nil
        if clearOfferAttachmentCache {
            cachedPosterURLByOfferID.removeAll(keepingCapacity: true)
        }
    }

    private func reloadTrackingMutation(affectedOfferId: String) {
        scheduleNotificationReconcile()
        reloadGeneration &+= 1
        let gen = reloadGeneration
        if let updatedOffer = try? offerRepo.fetchOffer(id: affectedOfferId) {
            if let idx = offers.firstIndex(where: { $0.id == updatedOffer.id }) {
                offers[idx] = updatedOffer
            }
            searchEngine.upsertOffer(updatedOffer, generation: gen)
        }
        if let latestParticipations = try? walletRepo.fetchParticipations() {
            participations = latestParticipations
        }
        // Rebuild only the small tracking index without re-reading or re-indexing 1,000+ offers.
        var activeMap: [String: OfferRecord] = [:]
        activeMap.reserveCapacity(offers.count)
        for offer in offers where offer.deletedAt == nil {
            activeMap[offer.id] = offer
        }
        searchEngine.rebuildParticipations(participations, offersByID: activeMap, generation: gen)
        cachedOffersByID = nil
        cachedOfferDetail = nil
        cachedActiveParticipationByOfferID = nil
        cachedAllTrackedRows = nil
        cachedCalendarEvents = nil
        cachedPendingProjection = nil
        cachedGlobalSearch = nil
        cachedFilteredDiscovery.removeAll(keepingCapacity: true)
        cachedGroupedDiscovery.removeAll(keepingCapacity: true)
        cachedFlatDiscoveryRows.removeAll(keepingCapacity: true)
        if let existing = cachedSidebarBadgeCounts {
            var nextCounts = existing.counts
            nextCounts.removeValue(forKey: .tracking)
            cachedSidebarBadgeCounts = (revision + 1, existing.refDay, nextCounts)
        }
        revision += 1
    }

    private func applyUpdatedOffer(_ updated: OfferRecord, favoriteOnly: Bool = false) {
        reloadGeneration &+= 1
        let gen = reloadGeneration
        if let idx = offers.firstIndex(where: { $0.id == updated.id }) {
            let previousAttachments = offers[idx].attachmentsJSON
            if updated.deletedAt != nil {
                offers.remove(at: idx)
                cachedPosterURLByOfferID.removeValue(forKey: updated.id)
            } else {
                offers[idx] = updated
                if previousAttachments != updated.attachmentsJSON {
                    cachedPosterURLByOfferID.removeValue(forKey: updated.id)
                }
            }
        } else if updated.deletedAt == nil {
            offers.insert(updated, at: 0)
        }
        searchEngine.upsertOffer(updated, generation: gen)
        if !favoriteOnly && updated.trackingState != .untracked { scheduleNotificationReconcile() }
        if favoriteOnly {
            // Toggling favorite never changes sidebar counts, institutions, pending, tracking, or wallet.
            let nextRev = revision + 1
            if let existing = cachedSidebarBadgeCounts {
                cachedSidebarBadgeCounts = (nextRev, existing.refDay, existing.counts)
            }
            if let existing = cachedInstitutionGroups {
                cachedInstitutionGroups = (nextRev, existing.refDay, existing.value)
            }
            if let existing = cachedFoldedOtherBankKeys {
                cachedFoldedOtherBankKeys = (nextRev, existing.refDay, existing.keys)
            }
            if let existing = cachedOtherPayBadge {
                cachedOtherPayBadge = (nextRev, existing.refDay, existing.value)
            }
            if let existing = cachedOtherBankBadge {
                cachedOtherBankBadge = (nextRev, existing.refDay, existing.value)
            }
            if let existing = cachedPendingProjection {
                cachedPendingProjection = (nextRev, existing.refDay, existing.value)
            }
            if let existing = cachedAllTrackedRows {
                cachedAllTrackedRows = (nextRev, existing.refDay, existing.rows, existing.byOfferID)
            }
            if var map = cachedOffersByID?.map {
                map[updated.id] = updated
                cachedOffersByID = (nextRev, map)
            }
            cachedOfferDetail = nil
            cachedGlobalSearch = nil
            cachedFilteredDiscovery.removeAll(keepingCapacity: true)
            cachedGroupedDiscovery.removeAll(keepingCapacity: true)
            cachedFlatDiscoveryRows.removeAll(keepingCapacity: true)
            revision = nextRev
        } else {
            invalidateDerivedCaches()
            revision += 1
        }
    }

    private func applyUpdatedEntitlement(_ updated: EntitlementRecord) {
        scheduleNotificationReconcile()
        reloadGeneration &+= 1
        let gen = reloadGeneration
        if let idx = entitlements.firstIndex(where: { $0.id == updated.id }) {
            if updated.deletedAt != nil {
                entitlements.remove(at: idx)
            } else {
                entitlements[idx] = updated
            }
        } else if updated.deletedAt == nil {
            entitlements.append(updated)
        }
        searchEngine.upsertEntitlement(updated, generation: gen)
        invalidateDerivedCaches()
        revision += 1
    }

    private func applyUpdatedUserProfile(_ updated: UserProfileRecord) {
        scheduleNotificationReconcile()
        reloadGeneration &+= 1
        searchEngine.advanceGeneration(reloadGeneration)
        userProfile = updated
        invalidateDerivedCaches()
        revision += 1
    }

    private func applyReloadSnapshot(_ snap: WalletRepository.WorkspaceReloadSnapshot, forceRevisionBump: Bool) {
        reloadGeneration &+= 1
        var anyDataChanged = false
        var shouldReconcileNotifications = false
        if holdings != snap.holdings { holdings = snap.holdings; anyDataChanged = true; shouldReconcileNotifications = true }
        if userProfile != snap.userProfile { userProfile = snap.userProfile; anyDataChanged = true; shouldReconcileNotifications = true }
        if participations != snap.participations { participations = snap.participations; anyDataChanged = true; shouldReconcileNotifications = true }
        if entitlements != snap.entitlements { entitlements = snap.entitlements; anyDataChanged = true; shouldReconcileNotifications = true }
        if offers != snap.offers {
            // Selectively invalidate only offers whose `attachmentsJSON` changed or were removed,
            // avoiding flushing the whole `cachedPosterURLByOfferID` and re-running FileManager.fileExists().
            if !cachedPosterURLByOfferID.isEmpty {
                var prevAttachmentsByID: [String: String] = [:]
                prevAttachmentsByID.reserveCapacity(offers.count)
                for old in offers { prevAttachmentsByID[old.id] = old.attachmentsJSON }
                var nextIDs = Set<String>()
                nextIDs.reserveCapacity(snap.offers.count)
                for next in snap.offers {
                    nextIDs.insert(next.id)
                    if prevAttachmentsByID[next.id] != next.attachmentsJSON {
                        cachedPosterURLByOfferID.removeValue(forKey: next.id)
                    }
                }
                for cachedID in Array(cachedPosterURLByOfferID.keys) where !nextIDs.contains(cachedID) {
                    cachedPosterURLByOfferID.removeValue(forKey: cachedID)
                }
            }
            offers = snap.offers
            anyDataChanged = true
            shouldReconcileNotifications = true
        }
        if shouldReconcileNotifications { scheduleNotificationReconcile() }
        if pendingSources != snap.pendingSources { pendingSources = snap.pendingSources; anyDataChanged = true }
        if trashedOffers != snap.trashedOffers { trashedOffers = snap.trashedOffers; anyDataChanged = true }
        if trashedEntitlements != snap.trashedEntitlements { trashedEntitlements = snap.trashedEntitlements; anyDataChanged = true }
        if travelPrograms != snap.travelPrograms { travelPrograms = snap.travelPrograms; anyDataChanged = true }
        if travelLounges != snap.travelLounges { travelLounges = snap.travelLounges; anyDataChanged = true }
        if travelTransfers != snap.travelTransfers { travelTransfers = snap.travelTransfers; anyDataChanged = true }
        // `sourceHealthStats` is observed directly by SidebarHealthFooterView and SettingsSplitView;
        // updating it must never bump global `revision` or flush discovery/tracking/wallet caches.
        if let stats = snap.sourceHealthStats, sourceHealthStats != stats {
            sourceHealthStats = stats
        }
        if anyDataChanged || forceRevisionBump || revision == 0 {
            invalidateDerivedCaches(clearOfferAttachmentCache: false)
            revision += 1
        }
    }

    public func refreshSourceHealthStats() {
        let range = SourceRepository.localDayUTCRange(for: referenceDate)
        if let stats = try? sourceRepo.fetchSourceStats(todayRange: range),
           sourceHealthStats != stats {
            sourceHealthStats = stats
        }
    }

    public func scheduleAsyncStatsRefresh() {
        guard asyncStatsTask == nil else { return }
        let repo = sourceRepo
        let range = SourceRepository.localDayUTCRange(for: referenceDate)
        asyncStatsTask = Task { @MainActor [weak self] in
            defer { self?.asyncStatsTask = nil }
            let stats = await Task.detached(priority: .utility) {
                try? repo.fetchSourceStats(todayRange: range)
            }.value
            guard let self, let stats, self.sourceHealthStats != stats else { return }
            self.sourceHealthStats = stats
        }
    }

    @ObservationIgnored private var lastBusinessDay = ISO8601Timestamp.civilDate(from: Date())
    @ObservationIgnored private var lastLocalDay = CalendarPlanner.civilDate(of: Date(), in: .autoupdatingCurrent)
    @ObservationIgnored private var lastZoneIdentifier = TimeZone.autoupdatingCurrent.identifier

    /// Refresh even without incoming messages (on local midnight, Shanghai business-day midnight, or timezone change).
    /// Existing progress and awards are not reset in place.
    public func refreshCalendarDayIfNeeded() {
        let localDay = referenceDate
        let businessDay = ISO8601Timestamp.civilDate(from: previewInstant)
        let zoneID = activeZone.identifier
        guard localDay != lastLocalDay || businessDay != lastBusinessDay || zoneID != lastZoneIdentifier else { return }
        lastLocalDay = localDay
        lastBusinessDay = businessDay
        lastZoneIdentifier = zoneID
        invalidateDerivedCaches()
        revision += 1
        scheduleAsyncReload()
        scheduleNotificationReconcile()
        if let runtime {
            Task { @MainActor in
                await runtime.purgeExpiredTrashIfDue()
            }
        }
    }

    public func scheduleAsyncReload() {
        if asyncReloadTask != nil {
            needsAnotherAsyncReload = true
            return
        }
        asyncReloadTask = Task { @MainActor [weak self] in
            defer { self?.asyncReloadTask = nil }
            while let self {
                self.needsAnotherAsyncReload = false
                await self.performReloadAsyncPass()
                if !self.needsAnotherAsyncReload { break }
            }
        }
    }

    public func reloadAsync() async {
        scheduleAsyncReload()
        while let task = asyncReloadTask {
            await task.value
        }
    }

    private func performReloadAsyncPass() async {
        // Reserve a distinct generation before yielding: a read begun before rollover or rollback
        // must not mutate `searchEngine` or commit first and invalidate a newer, post-mutation snapshot.
        reloadGeneration &+= 1
        let startGen = reloadGeneration
        let walletRepo = self.walletRepo
        let searchEngine = self.searchEngine
        let today = referenceDate
        let range = SourceRepository.localDayUTCRange(for: today)
        let instant = previewInstant

        let preparedResult: (WalletRepository.WorkspaceReloadSnapshot, LocalSearchEngine.PreparedWorkspaceSnapshot?)? =
            await Task.detached(priority: .userInitiated) {
                guard let loaded = Self.loadReloadSnapshot(
                    walletRepo: walletRepo,
                    instant: instant,
                    includeSourceStats: true,
                    todayRange: range
                ) else {
                    return nil
                }
                let prepared = searchEngine.prepareWorkspace(
                    offers: loaded.offers,
                    participations: loaded.participations,
                    entitlements: loaded.entitlements,
                    holdings: loaded.holdings,
                    generation: startGen,
                    asOf: today
                )
                return (loaded, prepared)
            }.value

        guard let (snap, prepared) = preparedResult else { return }
        // If a concurrent local mutation incremented `reloadGeneration` while this read was in flight,
        // do NOT commit the stale search index (preventing split-brain) and loop for a clean follow-up pass.
        guard reloadGeneration == startGen else {
            needsAnotherAsyncReload = true
            return
        }
        if let prepared {
            searchEngine.commitPreparedWorkspace(prepared, generation: startGen)
        }
        applyReloadSnapshot(snap, forceRevisionBump: false)
    }

    public func reload(includeSourceStats: Bool = false) {
        let today = referenceDate
        let range = SourceRepository.localDayUTCRange(for: today)
        let shouldIncludeStats = includeSourceStats || revision == 0
        guard let snap = Self.loadReloadSnapshot(
            walletRepo: walletRepo,
            instant: previewInstant,
            includeSourceStats: shouldIncludeStats,
            todayRange: range
        ) else {
            return
        }
        reloadGeneration &+= 1
        let gen = reloadGeneration
        searchEngine.rebuildWorkspace(
            offers: snap.offers,
            participations: snap.participations,
            entitlements: snap.entitlements,
            holdings: snap.holdings,
            generation: gen,
            asOf: today
        )
        applyReloadSnapshot(snap, forceRevisionBump: true)
    }

    private func recordManualUse(
        entitlementId: String, deltaMinorUnits: Int64, unit: MeasureUnit, errorMessage: String
    ) throws -> (EntitlementRecord, TargetedUndoToken) {
        let now = nextTimestamp()
        let entry = EntitlementLogEntry(
            id: UUID().uuidString, kind: .use, deltaMinorUnits: deltaMinorUnits,
            unit: unit, effectiveAt: now, origin: manualOrigin, createdAt: now
        )
        let updated: EntitlementRecord
        do {
            updated = try walletRepo.recordEntitlementUse(entitlementId: entitlementId, entry: entry, now: now)
        } catch {
            throw mapCoreError(error, defaultMessage: errorMessage)
        }
        applyUpdatedEntitlement(updated)
        return (updated, TargetedUndoToken(kind: .entitlementUse(entitlementId: entitlementId, logEntryId: entry.id)))
    }

    /// Delegate scoped receipt undo to the same kernel as confirmation.
    private func undoReceiptEffect(effect: ReceiptAppliedEffect, now: String) -> Bool {
        switch effect {
        case .appliedSharedPoolUsage(let handle):
            guard let result = try? sourceRepo.receipts.undoEntitlementReceiptConfirmation(
                handle, restorePendingFact: true, now: now
            ) else { return false }
            return !result.wasNoOp
        case .ignoredCampaignFact(let handle):
            return (try? sourceRepo.receipts.undoCampaignDismissal(handle, now: now)) != nil
        case .boundOffer(let handle):
            return (try? sourceRepo.undoPendingEnrollment(handle, now: now)) != nil
        }
    }

    private func locatePendingFact(id: String) -> (SourceRecord, PendingFactItem)? {
        for source in pendingSources {
            if let item = source.pendingFacts.first(where: { $0.id == id }) { return (source, item) }
        }
        return nil
    }

    private func matchedHoldingId(for offer: OfferRecord) -> String? {
        holdings.first { $0.active && IssuerRegistry.canonicalName(for: $0.institution) == offer.canonicalIssuer }?.id
    }

    private func matchedHoldingsSummary(for offer: OfferRecord) -> String {
        let matched = holdings.filter { $0.active && IssuerRegistry.canonicalName(for: $0.institution) == offer.canonicalIssuer }
        guard let first = matched.first else { return "待补充卡片信息" }
        if matched.count == 1 {
            return "\(first.name)\(first.last4.map { " · \($0)" } ?? "")"
        }
        return "\(first.name) 等 \(matched.count) 张"
    }

    private func activeParticipationMap() -> [String: ParticipationRecord] {
        let rev = revision
        let now = previewInstant
        let day = ISO8601Timestamp.civilDate(from: now)
        if let cached = cachedActiveParticipationByOfferID, cached.revision == rev, cached.day == day {
            return cached.map
        }
        let offersByID = offersByIDMap()
        var map: [String: ParticipationRecord] = [:]
        map.reserveCapacity(participations.count)
        for part in participations {
            guard let previous = map[part.offerId] else {
                map[part.offerId] = part
                continue
            }
            if let offer = offersByID[part.offerId], part.subjectHoldingId != nil || previous.subjectHoldingId != nil {
                // A future plan or a campaign-wide signup receipt must not displace this month's spend.
                func priority(_ p: ParticipationRecord) -> Int {
                    if !p.trackingEnabled { return 4 }
                    if p.subjectHoldingId == nil || CalendarPlanner.periodBounds(for: p.periodKey) == nil { return 3 }
                    return p.cardPeriod(for: offer, at: now).rawValue
                }
                let rank = priority(part), oldRank = priority(previous)
                if rank != oldRank {
                    if rank < oldRank { map[part.offerId] = part }
                    continue
                }
                if rank == ParticipationRecord.CardPeriod.upcoming.rawValue && part.periodKey != previous.periodKey {
                    if part.periodKey < previous.periodKey { map[part.offerId] = part }
                    continue
                }
            }
            if catalog.offerMeta[part.offerId]?.periodKey == part.periodKey { map[part.offerId] = part }
        }
        cachedActiveParticipationByOfferID = (rev, day, map)
        return map
    }

    private func entitlementsByLinkedOfferID() -> [String: [EntitlementRecord]] {
        let rev = revision
        if let cached = cachedEntitlementsByLinkedOfferID, cached.revision == rev {
            return cached.map
        }
        var map: [String: [EntitlementRecord]] = [:]
        for ent in entitlements {
            if let offerId = ent.linkedOfferId {
                map[offerId, default: []].append(ent)
            }
        }
        cachedEntitlementsByLinkedOfferID = (rev, map)
        return map
    }

    private func activeParticipation(for offerId: String) -> ParticipationRecord? {
        activeParticipationMap()[offerId]
    }

    private func makeOpenOccurrence(for offer: OfferRecord, participation: ParticipationRecord?) -> OpenOccurrenceSummary? {
        guard let participation, participation.trackingEnabled, offer.planningRules?.enrollmentMode == .manual else { return nil }
        guard let identity = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer], participations: [participation], holdings: holdings, profile: userProfile,
            from: previewInstant, to: referenceDate.addingDays(31).date(in: previewZone.identifier)!,
            localTimeZone: previewZone, includeInactiveStates: true
        ).first(where: { $0.identity.kind == .enrollmentWindow })?.identity else { return nil }
        let meta = catalog.offerMeta[offer.id]
        return OpenOccurrenceSummary(
            identity: identity,
            periodLabel: meta?.periodDisplay ?? participation.periodKey,
            deadlineLabel: meta?.deadlineDisplay ?? offer.deadline ?? "",
            enrollmentState: participation.occurrenceState(for: identity)?.status ?? participation.enrollmentState,
            isManualEnrollment: true
        )
    }

    private func classifyTrackingStatus(
        offer: OfferRecord,
        participation: ParticipationRecord,
        headline: ProgressSnapshot?,
        openOccurrence: OpenOccurrenceSummary?,
        linkedEntitlements: [EntitlementRecord]? = nil
    ) -> (String, TrackingStatusFilter, Set<TrackingPhaseFilter>) {
        var phases: Set<TrackingPhaseFilter> = []
        let linkedEnts = linkedEntitlements ?? (entitlementsByLinkedOfferID()[offer.id] ?? [])
        if linkedEnts.contains(where: { $0.state == .claimable }) {
            phases.insert(.claimable)
        }
        if linkedEnts.contains(where: { $0.state == .promised }) {
            phases.insert(.promised)
        }

        if let openOccurrence, openOccurrence.canConfirmNow {
            phases.insert(.needsEnrollment)
            return ("待报名 · \(openOccurrence.deadlineLabel)", .needsEnrollment, phases)
        }
        if headline?.isAchieved == true {
            phases.insert(.claimable)
            return ("已达标 · 待领取", .claimable, phases)
        }
        if openOccurrence?.enrollmentState == .enrolled || participation.enrollmentState == .enrolled {
            phases.insert(.inProgress)
            return (headline?.label ?? "已报名 · 进行中", .inProgress, phases)
        }
        phases.insert(.inProgress)
        return ("跟踪中", .inProgress, phases)
    }

    private func makeWalletRow(for item: EntitlementRecord, contextHoldingId: String?) -> WalletEntitlementRow {
        let decodedLogs = item.logs
        let balance = item.family == .voucherInstance
            ? nil
            : item.effectivePoolBalance(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier)
        let latestLog = decodedLogs.filter { $0.deletedAt == nil }.max(by: EntitlementLogEntry.chronological)
        let latestChangeText: String? = latestLog.map { log in
            let qty = ScaledQuantity(minorUnits: abs(log.deltaMinorUnits), unit: log.unit).formattedString
            switch log.kind {
            case .use: return "最近扣减 −\(qty)"
            case .grant: return "最近发放 +\(qty)"
            case .balanceCheckpoint: return "官方余额 \(qty)"
            case .calibration: return "手动校准 \(qty)"
            }
        }
        let refYear = referenceDate.year
        let expiryDisplay: String? = {
            if item.usesRollingBatches {
                if let earliest = item.earliestRollingExpiryBatch(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier) {
                    let yPrefix = earliest.date.year == refYear ? "" : "\(earliest.date.year)年"
                    let dayHint = earliest.daysRemaining == 0 ? "今天过期" : "\(yPrefix)\(earliest.date.month)月\(earliest.date.day)日过期"
                    return "\(earliest.quantity.formattedString) · \(dayHint)"
                }
                let resolved = item.resolvedRollingBatches(asOf: referenceDate, timeZoneIdentifier: previewZone.identifier)
                if let nextPending = resolved.pending.first {
                    let pendingQty = ScaledQuantity(minorUnits: resolved.pendingTotalMinorUnits, unit: resolved.unit)
                    if let avail = nextPending.availableFrom {
                        let yPrefix = avail.year == refYear ? "" : "\(avail.year)年"
                        return "待到账 \(pendingQty.formattedString)（\(yPrefix)\(avail.month)月\(avail.day)日）"
                    }
                    return "待到账 \(pendingQty.formattedString)"
                }
                return "滚动过期 · 暂无在途点数"
            }
            if item.state == .promised, let rawPayout = item.expectedPayoutDeadline,
               let parsed = CalendarPlanner.parseDeadline(rawPayout) {
                let d: CivilDate = switch parsed {
                case .dateOnly(let civil): civil
                case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: previewZone)
                }
                let yPrefix = d.year == refYear ? "" : "\(d.year)年"
                return "预计 \(yPrefix)\(d.month)月\(d.day)日前"
            }
            if item.family == .allowancePool, item.state == .available,
               let balance, balance.minorUnits <= 0 {
                return nil
            }
            guard let rawExpiry = item.expiresAt, let parsed = CalendarPlanner.parseDeadline(rawExpiry) else {
                return nil
            }
            let d: CivilDate = switch parsed {
            case .dateOnly(let civil): civil
            case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: previewZone)
            }
            let yPrefix = d.year == refYear ? "" : "\(d.year)年"
            return "\(yPrefix)\(d.month)月\(d.day)日 到期"
        }()
        return WalletEntitlementRow(
            entitlement: item, contextHoldingId: contextHoldingId, balance: balance,
            displayValue: balance?.formattedString ?? item.valueDisplay,
            sharedCardCount: item.linkedHoldingIds.count,
            latestChangeText: latestChangeText,
            expiryDisplay: expiryDisplay
        )
    }

    private func detectIssuerKey(in loweredText: String) -> String? {
        let extracted = IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: loweredText)
        if let preferred = extracted.first(where: { key in
            guard let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) else { return false }
            return known.domain == .bank || known.domain == .airline || known.domain == .payment
        }) {
            return preferred
        }
        return extracted.first
    }

    private func extractLast4(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:尾号\s*|[*•]{2,4})(\d{4})"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    private func extractBenefitSnippet(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"满\s*[¥￥]?\d+[^，。；\n]{1,16}"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range, in: text) else {
            return nil
        }
        return String(text[r])
    }

    private func mapCoreError(_ error: Error, defaultMessage: String) -> WorkspaceWriteError {
        if let writeError = error as? WorkspaceWriteError { return writeError }
        if let limit = error as? MonthlyRedemptionCapError { return .invalidQuantity(limit.localizedDescription) }
        switch error {
        case WriteConflict.invalidQuantity,
             ReceiptConfirmationError.incompatibleEntitlementFamily,
             ReceiptConfirmationError.unsupportedFactCategory,
             ReceiptConfirmationError.issuerMismatch,
             ReceiptConfirmationError.targetNotInCandidates,
             ReceiptConfirmationError.rejectedByEvidenceGuard:
            return .invalidQuantity(defaultMessage)
        case is WalletRepositoryError, is OfferRepositoryError,
             ReceiptConfirmationError.sourceNotFound,
             ReceiptConfirmationError.entitlementNotFound:
            return .recordNotFound(defaultMessage)
        default:
            return .staleState(defaultMessage)
        }
    }

    private func nextTimestamp() -> String {
        if fixedReferenceDate == nil {
            return ISO8601Timestamp.string()
        }
        mutationSequence += 1
        let seconds = 10 + mutationSequence
        return String(format: "2026-12-18T02:%02d:%02dZ", (45 + seconds / 60) % 60, seconds % 60)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
