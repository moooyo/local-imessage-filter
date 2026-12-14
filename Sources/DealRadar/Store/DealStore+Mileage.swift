import DealRadarAppCore
import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Computed Mileage Summaries (Delegated to Cross-Platform `MileageWorkspaceStore`)

    public var totalTrackedMiles: Double { mileageStore.totalTrackedMiles }
    public var totalTrackedSegments: Double { mileageStore.totalTrackedSegments }
    public var mileageExpiringSoonAccountCount: Int { mileageStore.expiringSoonAccountCount }
    public var linkedMileageAccountCount: Int { mileageStore.linkedAccountCount }
    public var totalMilesExpiringWithin90Days: Double { mileageStore.totalMilesExpiringWithin90Days }

    public func directAPIEndpointCount(for issuerName: String) -> Int {
        mileageStore.directAPIEndpointCount(for: issuerName)
    }

    public func refreshAirlineCredentialCache() {
        mileageStore.refreshCredentialCache()
    }

    public var selectedMileageAccount: MileageAccount? {
        guard let id = selectedMileageAccountID else { return mileageAccounts.first }
        return mileageAccounts.first(where: { $0.id == id }) ?? mileageAccounts.first
    }

    public func activeAirlineCampaigns(for issuerName: String) -> [DealSummaryRow] {
        mileageStore.activeAirlineCampaigns(for: issuerName)
    }

    public func navigateToAirlineCampaign(_ dealID: UUID) {
        openDeal(id: dealID, destination: .activeCampaigns)
    }

    public func creditRecentAPIGainToCampaign(accountID: UUID, dealID: UUID) {
        mileageStore.creditRecentAPIGainToCampaign(accountID: accountID, dealID: dealID)
    }

    public func creditRecentAPISegmentsToCampaign(accountID: UUID, dealID: UUID) {
        mileageStore.creditRecentAPISegmentsToCampaign(accountID: accountID, dealID: dealID)
    }

    // MARK: - Seeding & CRUD

    public func seedDomesticFourAirlines() {
        mileageStore.seedDomesticFourAirlines()
    }

    public func addMileageAccount(from preset: AirlineMileageProgramPreset) {
        mileageStore.addAccount(from: preset) { [weak self] id in
            self?.selectedMileageAccountID = id
        }
    }

    public func addCustomMileageAccount(
        issuerName: String,
        programName: String,
        unitLabel: String,
        policy: MileageExpiryPolicy,
        expiryMonths: Int,
        initialBalance: Double
    ) {
        mileageStore.addCustomAccount(
            issuerName: issuerName,
            programName: programName,
            unitLabel: unitLabel,
            policy: policy,
            expiryMonths: expiryMonths,
            initialBalance: initialBalance
        ) { [weak self] id in
            self?.selectedMileageAccountID = id
        }
    }

    public func updateMileageAccount(_ updated: MileageAccount) {
        mileageStore.updateAccount(updated)
    }

    public func deleteMileageAccount(_ accountID: UUID) {
        mileageStore.deleteAccount(accountID)
    }

    // MARK: - Balance Checkpoints, Deltas & Expiry Batches

    public func recordMileageCheckpoint(
        accountID: UUID,
        balance: Double,
        asOf: Date = Date(),
        source: MileageSyncSource = .manual,
        tierName: String? = nil,
        memberNumberMasked: String? = nil,
        expiringBatches: [ParsedMileageExpiryBatch] = [],
        replaceBatchesFromSameSource: Bool = false,
        note: String = "",
        sourceLabel: String = ""
    ) {
        mileageStore.recordCheckpoint(
            accountID: accountID,
            balance: balance,
            asOf: asOf,
            source: source,
            tierName: tierName,
            memberNumberMasked: memberNumberMasked,
            expiringBatches: expiringBatches,
            replaceBatchesFromSameSource: replaceBatchesFromSameSource,
            note: note,
            sourceLabel: sourceLabel
        )
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        mileageStore.addDelta(accountID: accountID, signedDelta: signedDelta, note: note)
    }

    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        mileageStore.setEventExcluded(accountID: accountID, eventID: eventID, isExcluded: isExcluded)
    }

    public func saveMileageExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double, note: String) {
        mileageStore.saveExpiryBatch(accountID: accountID, expireDate: expireDate, milesAmount: milesAmount, note: note)
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        mileageStore.setBatchResolved(accountID: accountID, batchID: batchID, isResolved: isResolved)
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        mileageStore.deleteBatch(accountID: accountID, batchID: batchID)
    }

    // MARK: - Multi-Source Sync

    public func analyzeAndApplyMileageFromInput(
        accountID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> ParsedMileageSnapshot? {
        await mileageStore.analyzeAndApplyFromInput(
            accountID: accountID,
            text: text,
            imageURLs: imageURLs,
            settings: settings
        )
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
        await mileageStore.refreshAllLinkedAccounts(
            onlyDue: onlyDue,
            intervalHours: settings.clampedMileageAutoRefreshIntervalHours,
            showToastFeedback: showToastFeedback
        )
    }

    // MARK: - Scheduled Background Auto-Refresh

    public func setMileageAutoRefresh(enabled: Bool, intervalHours: Int? = nil) {
        var updated = settings
        updated.mileageAutoRefreshEnabled = enabled
        if let intervalHours {
            updated.mileageAutoRefreshIntervalHours = min(48, max(1, intervalHours))
        }
        settings = updated
        Task { [repository] in
            try? await repository.saveSettings(updated)
        }
        if enabled {
            startMileageAutoRefreshLoop()
            showToast("已开启航司里程定时自动刷新（每 \(updated.clampedMileageAutoRefreshIntervalHours) 小时）")
        } else {
            stopMileageAutoRefreshLoop()
            showToast("已暂停航司里程定时自动刷新")
        }
    }

    public func startMileageAutoRefreshLoop() {
        mileageAutoRefreshTask?.cancel()
        guard settings.mileageAutoRefreshEnabled else {
            mileageAutoRefreshTask = nil
            return
        }
        mileageAutoRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                guard let self else { return }
                if self.settings.mileageAutoRefreshEnabled {
                    _ = await self.refreshAllLinkedMileageAccounts(onlyDue: true, showToastFeedback: false)
                }
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    public func stopMileageAutoRefreshLoop() {
        mileageAutoRefreshTask?.cancel()
        mileageAutoRefreshTask = nil
    }
}
