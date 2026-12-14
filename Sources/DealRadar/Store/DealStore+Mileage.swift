import DealRadarCore
import DealRadarWebIngestion
import Foundation

extension DealStore {

    private var mileageService: MileageOperationsService {
        MileageOperationsService(
            repository: repository,
            aiPipeline: aiPipeline,
            directClient: LiveAirlineMileageDirectClient()
        )
    }

    // MARK: - Computed Mileage Summaries

    public var totalTrackedMiles: Double {
        mileageAccounts.reduce(0) { $0 + $1.currentBalance }
    }

    public var totalTrackedSegments: Double {
        mileageAccounts.reduce(0) { $0 + $1.qualifyingSegments }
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

    /// Refreshes the Keychain endpoint-count cache off `@MainActor` so Keychain IPC never blocks UI frames.
    public func refreshAirlineCredentialCache() {
        let accountsSnapshot = mileageAccounts
        let service = mileageService
        Task { [weak self] in
            let counts = await service.loadDirectAPIEndpointCounts(for: accountsSnapshot)
            self?.directAPIEndpointCountByIssuer = counts
        }
    }

    public var totalMilesExpiringWithin90Days: Double {
        let now = Date()
        return mileageAccounts.reduce(0) { $0 + $1.expiringMiles(withinDays: 90, now: now) }
    }

    public var selectedMileageAccount: MileageAccount? {
        guard let id = selectedMileageAccountID else { return mileageAccounts.first }
        return mileageAccounts.first(where: { $0.id == id }) ?? mileageAccounts.first
    }

    /// Returns active `.airline` campaigns matching a mileage account's canonical issuer name.
    public func activeAirlineCampaigns(for issuerName: String) -> [DealSummaryRow] {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return activeAirlineCampaigns.filter { row in
            let rowCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: row.issuerName)?.canonicalName ?? row.issuerName
            return rowCanonical == canonical
        }
    }

    /// Jumps from the Airline Mileage workspace directly to a linked airline campaign's detail & progress ledger.
    public func navigateToAirlineCampaign(_ dealID: UUID) {
        openDeal(id: dealID, destination: .activeCampaigns)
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

    // MARK: - Seeding & CRUD (Expiry Reminders & Widgets Reconciled Reactively by DealRepositorySubscribers)

    public func seedDomesticFourAirlines() {
        Task { [weak self, repository] in
            do {
                let created = try await repository.seedPresetMileageAccounts(AirlineMileageCatalog.featuredDomesticFour)
                if created.isEmpty {
                    self?.showToast("国内三大航 + 吉祥航空账户均已在列表中")
                } else {
                    self?.showToast("已添加 \(created.count) 家航司里程账户（三大航 + 吉祥）")
                }
            } catch {
                self?.showToast("添加航司失败：\(error.localizedDescription)")
            }
        }
    }

    public func addMileageAccount(from preset: AirlineMileageProgramPreset) {
        Task { [weak self, repository] in
            do {
                let created = try await repository.seedPresetMileageAccounts([preset])
                if let first = created.first {
                    self?.selectedMileageAccountID = first.id
                    self?.showToast("已添加「\(preset.issuerName) · \(preset.programName)」")
                } else if let existing = await repository.loadMileageAccount(issuerName: preset.issuerName) {
                    self?.selectedMileageAccountID = existing.id
                    self?.showToast("「\(preset.issuerName)」已在追踪列表中")
                }
            } catch {
                self?.showToast("添加失败：\(error.localizedDescription)")
            }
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
        let trimmedIssuer = issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIssuer.isEmpty else { return }
        Task { [weak self, repository] in
            do {
                let account = MileageAccount(
                    issuerName: trimmedIssuer,
                    programName: programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(trimmedIssuer)会员" : programName,
                    unitLabel: unitLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "里程" : unitLabel,
                    expiryPolicy: policy,
                    expiryMonths: expiryMonths
                )
                let saved = try await repository.upsertMileageAccount(account)
                if initialBalance > 0 {
                    _ = try await repository.appendMileageCheckpoint(
                        accountID: saved.id,
                        balance: initialBalance,
                        asOf: Date(),
                        source: .manual,
                        note: "初始余额录入",
                        sourceLabel: "初始录入"
                    )
                }
                self?.selectedMileageAccountID = saved.id
                self?.showToast("已添加「\(saved.issuerName)」里程账户")
            } catch {
                self?.showToast("添加失败：\(error.localizedDescription)")
            }
        }
    }

    public func updateMileageAccount(_ updated: MileageAccount) {
        Task { [weak self, repository] in
            do {
                let saved = try await repository.upsertMileageAccount(updated)
                self?.showToast("已保存「\(saved.issuerName)」账户信息")
            } catch {
                self?.showToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    public func deleteMileageAccount(_ accountID: UUID) {
        Task { [weak self, repository] in
            try? await repository.softDeleteMileageAccount(id: accountID)
            self?.showToast("已移除该航司里程账户")
        }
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
        Task { [weak self, repository] in
            do {
                let updated = try await repository.appendMileageCheckpoint(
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
                self?.showToast("已更新「\(updated.issuerName)」里程余额：\(updated.formattedBalance())")
            } catch {
                self?.showToast("更新失败：\(error.localizedDescription)")
            }
        }
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        Task { [weak self, repository] in
            do {
                let (updated, _) = try await repository.appendMileageDelta(
                    accountID: accountID,
                    signedDelta: signedDelta,
                    effectiveAt: Date(),
                    source: .manual,
                    note: note,
                    sourceLabel: signedDelta >= 0 ? "手动入账" : "手动扣减"
                )
                self?.showToast("已记录变动，当前余额 \(updated.formattedBalance())")
            } catch {
                self?.showToast("记账失败：\(error.localizedDescription)")
            }
        }
    }

    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [weak self, repository] in
            _ = try? await repository.setMileageEventExcluded(accountID: accountID, eventID: eventID, isExcluded: isExcluded)
            self?.showToast(isExcluded ? "已排除此条里程流水并重算" : "已恢复计入此条流水")
        }
    }

    public func saveMileageExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double, note: String) {
        guard milesAmount > 0 else { return }
        Task { [weak self, repository] in
            let batch = MileageExpiryBatch(
                accountID: accountID,
                expireDate: expireDate,
                milesAmount: milesAmount,
                source: .manual,
                note: note
            )
            try? await repository.upsertMileageExpiryBatch(batch)
            self?.showToast("已添加里程到期批次")
        }
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        Task { [weak self, repository] in
            try? await repository.setMileageExpiryBatchResolved(batchID: batchID, accountID: accountID, isResolved: isResolved)
            self?.showToast(isResolved ? "已标记该批次处理完成" : "已恢复为待处理")
        }
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        Task { [weak self, repository] in
            try? await repository.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
            self?.showToast("已删除该到期批次")
        }
    }

    // MARK: - Multi-Source Sync (Delegated to Shared `MileageOperationsService`)

    public func analyzeAndApplyMileageFromInput(
        accountID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> ParsedMileageSnapshot? {
        let outcome = await mileageService.analyzeAndApplySnapshot(
            accountID: accountID,
            text: text,
            imageURLs: imageURLs,
            settings: settings
        )
        showToast(outcome.toastMessage)
        return outcome.snapshot
    }

    @discardableResult
    public func silentRefreshMileageAccount(_ accountID: UUID, showToastFeedback: Bool = true) async -> Bool {
        refreshingMileageAccountID = accountID
        defer {
            if refreshingMileageAccountID == accountID {
                refreshingMileageAccountID = nil
            }
        }
        let result = await mileageService.refreshAccountDirectly(accountID: accountID)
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

        let summary = await mileageService.refreshAllLinkedAccounts(
            onlyDue: onlyDue,
            intervalHours: settings.clampedMileageAutoRefreshIntervalHours,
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
