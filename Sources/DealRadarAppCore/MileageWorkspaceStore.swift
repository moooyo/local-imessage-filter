import DealRadarCore
import Foundation
import Observation

/// Cross-platform `@Observable @MainActor` store owning Airline Mileage state, reactive GRDB
/// observations, Keychain Direct-API endpoint caching, CRUD ledger mutations, and Direct-API / AI
/// refresh orchestration — shared verbatim by macOS (`DealStore`) and iOS (`IOSDealStore`).
@Observable
@MainActor
public final class MileageWorkspaceStore {
    public var accounts: [MileageAccount] = []
    public var activeAirlineCampaigns: [DealSummaryRow] = []
    public var directAPIEndpointCountByIssuer: [String: Int] = [:]
    public var refreshingAccountID: UUID?
    public var isBatchRefreshing: Bool = false
    public var recentAPIMileageGainByAccountID: [UUID: Double] = [:]
    public var recentAPISegmentGainByAccountID: [UUID: Double] = [:]

    public let repository: DealRepository
    public let mileageService: MileageOperationsService
    public let mutationCoordinator: DealMutationCoordinator

    private let platformPrefix: String
    private let onToast: @MainActor (String) -> Void
    private var accountsObservationTask: Task<Void, Never>?
    private var airlineCampaignsObservationTask: Task<Void, Never>?
    private var hasLoadedCredentialCache = false
    private var lastObservedCanonicalIssuers: Set<String> = []

    public init(
        services: DealRadarAppServices,
        platformPrefix: String = "",
        onToast: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.repository = services.repository
        self.mileageService = services.mileageService
        self.mutationCoordinator = services.mutationCoordinator
        self.platformPrefix = platformPrefix
        self.onToast = onToast
    }

    // MARK: - Reactive GRDB Observations

    public func startObserving(
        onAccountsUpdated: (@MainActor ([MileageAccount]) -> Void)? = nil
    ) {
        accountsObservationTask?.cancel()
        accountsObservationTask = Task { [weak self, repository] in
            do {
                for try await loaded in repository.observeMileageAccounts() {
                    guard !Task.isCancelled, let self else { break }
                    self.accounts = loaded
                    onAccountsUpdated?(loaded)
                    let canonicalIssuers = Set(
                        loaded.map { IssuerRegistry.matchKnownIssuer(rawIssuer: $0.issuerName)?.canonicalName ?? $0.issuerName }
                    )
                    if !self.hasLoadedCredentialCache || canonicalIssuers != self.lastObservedCanonicalIssuers {
                        self.hasLoadedCredentialCache = true
                        self.lastObservedCanonicalIssuers = canonicalIssuers
                        self.refreshCredentialCache()
                    }
                }
            } catch {
                // Stream terminates on teardown.
            }
        }

        airlineCampaignsObservationTask?.cancel()
        airlineCampaignsObservationTask = Task { [weak self, repository] in
            do {
                for try await rows in repository.observeActiveAirlineCampaigns() {
                    guard !Task.isCancelled, let self else { break }
                    self.activeAirlineCampaigns = rows
                }
            } catch {
                // Stream terminates on teardown.
            }
        }
    }

    public func stopObserving() {
        accountsObservationTask?.cancel()
        accountsObservationTask = nil
        airlineCampaignsObservationTask?.cancel()
        airlineCampaignsObservationTask = nil
    }

    // MARK: - Computed Summaries

    public var totalTrackedMiles: Double {
        accounts.reduce(0) { $0 + $1.currentBalance }
    }

    public var totalTrackedSegments: Double {
        accounts.reduce(0) { $0 + $1.qualifyingSegments }
    }

    public var expiringSoonAccountCount: Int {
        let now = Date()
        return accounts.filter { $0.expiringMiles(withinDays: 90, now: now) > 0 }.count
    }

    public var totalMilesExpiringWithin90Days: Double {
        let now = Date()
        return accounts.reduce(0) { $0 + $1.expiringMiles(withinDays: 90, now: now) }
    }

    public var linkedAccountCount: Int {
        accounts.filter { directAPIEndpointCount(for: $0.issuerName) > 0 }.count
    }

    public func directAPIEndpointCount(for issuerName: String) -> Int {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return directAPIEndpointCountByIssuer[canonical] ?? 0
    }

    public func activeAirlineCampaigns(for issuerName: String) -> [DealSummaryRow] {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return activeAirlineCampaigns.filter { row in
            let rowCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: row.issuerName)?.canonicalName ?? row.issuerName
            return rowCanonical == canonical
        }
    }

    /// Refreshes the Keychain endpoint-count cache off `@MainActor` so Keychain IPC never stalls UI frames.
    public func refreshCredentialCache() {
        let accountsSnapshot = accounts
        let service = mileageService
        Task { [weak self] in
            let counts = await service.loadDirectAPIEndpointCounts(for: accountsSnapshot)
            self?.directAPIEndpointCountByIssuer = counts
        }
    }

    // MARK: - Campaign Gain Credit

    public func creditRecentAPIGainToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPIMileageGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = accounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        let coordinator = mutationCoordinator
        let sourceLabel = platformPrefix.isEmpty ? "直连 API 同步" : "\(platformPrefix) 直连 API"
        Task { [weak self] in
            if let derived = await coordinator.addCampaignProgressDelta(
                dealID: dealID,
                delta: gain,
                note: "\(issuer) 直连 API 同步新增里程",
                sourceLabel: sourceLabel
            ) {
                self?.onToast(derived.reachedTarget ? "已计入里程进度，活动已达标" : "已将新增里程计入活动进度")
            }
        }
    }

    public func creditRecentAPISegmentsToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPISegmentGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = accounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        let coordinator = mutationCoordinator
        let sourceLabel = platformPrefix.isEmpty ? "直连 API 同步" : "\(platformPrefix) 直连 API"
        Task { [weak self] in
            if let derived = await coordinator.addCampaignProgressDelta(
                dealID: dealID,
                delta: gain,
                note: "\(issuer) 直连 API 同步新增航段",
                sourceLabel: sourceLabel
            ) {
                self?.onToast(derived.reachedTarget ? "已计入航段进度，活动已达标" : "已将新增航段计入活动进度")
            }
        }
    }

    // MARK: - Seeding & CRUD

    public func seedDomesticFourAirlines() {
        Task { [weak self, repository] in
            do {
                let created = try await repository.seedPresetMileageAccounts(AirlineMileageCatalog.featuredDomesticFour)
                if created.isEmpty {
                    self?.onToast("国内三大航 + 吉祥航空账户均已在列表中")
                } else {
                    self?.onToast("已添加 \(created.count) 家航司里程账户（三大航 + 吉祥）")
                }
            } catch {
                self?.onToast("添加航司失败：\(error.localizedDescription)")
            }
        }
    }

    public func addAccount(
        from preset: AirlineMileageProgramPreset,
        onSelected: (@MainActor (UUID) -> Void)? = nil
    ) {
        Task { [weak self, repository] in
            do {
                let created = try await repository.seedPresetMileageAccounts([preset])
                if let first = created.first {
                    onSelected?(first.id)
                    self?.onToast("已添加「\(preset.issuerName) · \(preset.programName)」")
                } else if let existing = await repository.loadMileageAccount(issuerName: preset.issuerName) {
                    onSelected?(existing.id)
                    self?.onToast("「\(preset.issuerName)」已在追踪列表中")
                }
            } catch {
                self?.onToast("添加失败：\(error.localizedDescription)")
            }
        }
    }

    public func addCustomAccount(
        issuerName: String,
        programName: String,
        unitLabel: String,
        policy: MileageExpiryPolicy,
        expiryMonths: Int,
        initialBalance: Double,
        onSelected: (@MainActor (UUID) -> Void)? = nil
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
                onSelected?(saved.id)
                self?.onToast("已添加「\(saved.issuerName)」里程账户")
            } catch {
                self?.onToast("添加失败：\(error.localizedDescription)")
            }
        }
    }

    public func updateAccount(_ updated: MileageAccount) {
        Task { [weak self, repository] in
            do {
                let saved = try await repository.upsertMileageAccount(updated)
                self?.onToast("已保存「\(saved.issuerName)」账户信息")
            } catch {
                self?.onToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    public func updateAccountFields(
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
                self?.onToast("已保存「\(saved.issuerName)」账户信息")
            } catch {
                self?.onToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    public func deleteAccount(_ accountID: UUID) {
        Task { [weak self, repository] in
            try? await repository.softDeleteMileageAccount(id: accountID)
            self?.onToast("已移除该航司里程账户")
        }
    }

    // MARK: - Ledger Mutations (Checkpoints, Deltas & Expiry Batches)

    public func recordCheckpoint(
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
        let resolvedLabel = sourceLabel.isEmpty
            ? (platformPrefix.isEmpty ? "手动校准" : "\(platformPrefix) 校准")
            : sourceLabel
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
                    sourceLabel: resolvedLabel
                )
                self?.onToast("已更新「\(updated.issuerName)」里程余额：\(updated.formattedBalance())")
            } catch {
                self?.onToast("更新失败：\(error.localizedDescription)")
            }
        }
    }

    public func addDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        let defaultLabel = signedDelta >= 0
            ? (platformPrefix.isEmpty ? "手动入账" : "\(platformPrefix) 记账")
            : (platformPrefix.isEmpty ? "手动扣减" : "\(platformPrefix) 记账")
        Task { [weak self, repository] in
            do {
                let (updated, _) = try await repository.appendMileageDelta(
                    accountID: accountID,
                    signedDelta: signedDelta,
                    effectiveAt: Date(),
                    source: .manual,
                    note: note,
                    sourceLabel: defaultLabel
                )
                self?.onToast("已记录变动，当前余额 \(updated.formattedBalance())")
            } catch {
                self?.onToast("记账失败：\(error.localizedDescription)")
            }
        }
    }

    public func setEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [weak self, repository] in
            if let updated = try? await repository.setMileageEventExcluded(
                accountID: accountID,
                eventID: eventID,
                isExcluded: isExcluded
            ) {
                self?.onToast(
                    isExcluded
                        ? "已排除此条里程流水，当前余额：\(updated.formattedBalance())"
                        : "已恢复计入此条流水，当前余额：\(updated.formattedBalance())"
                )
            }
        }
    }

    public func saveExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double, note: String = "") {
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
            self?.onToast("已添加里程到期批次")
        }
    }

    public func setBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        Task { [weak self, repository] in
            try? await repository.setMileageExpiryBatchResolved(batchID: batchID, accountID: accountID, isResolved: isResolved)
            self?.onToast(isResolved ? "已标记该批次处理完成" : "已恢复为待处理")
        }
    }

    public func deleteBatch(accountID: UUID, batchID: UUID) {
        Task { [weak self, repository] in
            try? await repository.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
            self?.onToast("已删除该到期批次")
        }
    }

    // MARK: - AI Screenshot & Direct-API Refresh

    public func analyzeAndApplyFromInput(
        accountID: UUID,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot? {
        let prefix = platformPrefix.isEmpty ? "" : "\(platformPrefix) "
        let outcome = await mileageService.analyzeAndApplySnapshot(
            accountID: accountID,
            text: text,
            imageURLs: imageURLs,
            settings: settings,
            sourceLabelPrefix: prefix
        )
        onToast(outcome.toastMessage)
        return outcome.snapshot
    }

    public func updateFromPhotoData(accountID: UUID, imageData: Data) async {
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            onToast("读取截图失败")
            return
        }
        let settings = await repository.loadSettings()
        _ = await analyzeAndApplyFromInput(
            accountID: accountID,
            text: "",
            imageURLs: [stored.fileURL],
            settings: settings
        )
    }

    @discardableResult
    public func silentRefreshAccount(_ accountID: UUID, showToastFeedback: Bool = true) async -> Bool {
        refreshingAccountID = accountID
        defer {
            if refreshingAccountID == accountID {
                refreshingAccountID = nil
            }
        }
        let result = await mileageService.refreshAccountDirectly(
            accountID: accountID,
            platformPrefix: platformPrefix
        )
        applyDirectRefreshSideEffects(result, showToastFeedback: showToastFeedback)
        refreshCredentialCache()
        if case .success = result.outcome { return true }
        return false
    }

    @discardableResult
    public func refreshAllLinkedAccounts(
        onlyDue: Bool = false,
        intervalHours: Int,
        showToastFeedback: Bool = true
    ) async -> MileageBatchRefreshSummary {
        guard !isBatchRefreshing else {
            return MileageBatchRefreshSummary()
        }
        isBatchRefreshing = true
        defer { isBatchRefreshing = false }

        let summary = await mileageService.refreshAllLinkedAccounts(
            onlyDue: onlyDue,
            intervalHours: intervalHours,
            platformPrefix: platformPrefix,
            onAccountStarting: { [weak self] id in
                await MainActor.run { self?.refreshingAccountID = id }
            },
            onAccountFinished: { [weak self] result in
                await MainActor.run {
                    if self?.refreshingAccountID == result.accountID {
                        self?.refreshingAccountID = nil
                    }
                    self?.applyDirectRefreshSideEffects(result, showToastFeedback: false)
                }
            }
        )
        if summary.attemptedCount > 0 {
            refreshCredentialCache()
        }
        if showToastFeedback {
            onToast(summary.toastSummary)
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
            onToast(result.toastMessage)
        }
    }
}
