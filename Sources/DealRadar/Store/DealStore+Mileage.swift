import DealRadarCore
import Foundation

extension DealStore {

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

    /// Credits the positive mileage delta observed during the latest Direct API refresh onto an active airline
    /// mileage-accumulation campaign, clearing the pending gain banner to prevent accidental double-counting.
    public func creditRecentAPIGainToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPIMileageGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = mileageAccounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        addCampaignProgressDelta(
            dealID,
            delta: gain,
            note: "\(issuer) 直连 API 同步新增里程"
        )
    }

    /// Credits the positive qualifying-segment delta observed during the latest Direct API refresh onto
    /// an active airline flight-segment challenge campaign.
    public func creditRecentAPISegmentsToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPISegmentGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = mileageAccounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        addCampaignProgressDelta(
            dealID,
            delta: gain,
            note: "\(issuer) 直连 API 同步新增航段"
        )
    }

    // MARK: - Seeding & CRUD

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
        Task { [weak self, repository, notifications] in
            do {
                let saved = try await repository.upsertMileageAccount(updated)
                notifications.reconcileMileageExpiryReminders(for: saved)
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
        Task { [weak self, repository, notifications] in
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
                notifications.reconcileMileageExpiryReminders(for: updated)
                self?.showToast("已更新「\(updated.issuerName)」里程余额：\(updated.formattedBalance())")
            } catch {
                self?.showToast("更新失败：\(error.localizedDescription)")
            }
        }
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        Task { [weak self, repository, notifications] in
            do {
                let (updated, _) = try await repository.appendMileageDelta(
                    accountID: accountID,
                    signedDelta: signedDelta,
                    effectiveAt: Date(),
                    source: .manual,
                    note: note,
                    sourceLabel: signedDelta >= 0 ? "手动入账" : "手动扣减"
                )
                notifications.reconcileMileageExpiryReminders(for: updated)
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
        Task { [weak self, repository, notifications] in
            let batch = MileageExpiryBatch(
                accountID: accountID,
                expireDate: expireDate,
                milesAmount: milesAmount,
                source: .manual,
                note: note
            )
            try? await repository.upsertMileageExpiryBatch(batch)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast("已添加里程到期批次")
        }
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        Task { [weak self, repository, notifications] in
            try? await repository.setMileageExpiryBatchResolved(batchID: batchID, accountID: accountID, isResolved: isResolved)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast(isResolved ? "已标记该批次处理完成" : "已恢复为待处理")
        }
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        Task { [weak self, repository, notifications] in
            try? await repository.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast("已删除该到期批次")
        }
    }

    // MARK: - Multi-Source Sync (Screenshot AI + Direct API Refresh)

    /// Parses a pasted text or App screenshot of an airline mileage screen and commits it as an authoritative checkpoint.
    public func analyzeAndApplyMileageFromInput(
        accountID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> ParsedMileageSnapshot? {
        guard let account = await repository.loadMileageAccount(id: accountID) else { return nil }
        let snapshot = await aiAnalyzer.analyzeMileageSnapshot(
            account: account,
            text: text,
            imageURLs: imageURLs,
            settings: settings
        )
        guard snapshot.hasUsefulData else {
            showToast("未能从内容中识别出里程余额或到期批次")
            return nil
        }
        let inputSource: MileageSyncSource = imageURLs.isEmpty ? .manual : .screenshot
        if let balance = snapshot.availableBalance {
            if let updated = try? await repository.appendMileageCheckpoint(
                accountID: accountID,
                balance: balance,
                asOf: Date(),
                source: inputSource,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                expiringBatches: snapshot.expiringBatches,
                replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                note: snapshot.summaryNote,
                sourceLabel: imageURLs.isEmpty ? "文本解析" : "截图识别"
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                let segSuffix = snapshot.qualifyingSegments != nil ? " · \(updated.formattedSegments())" : ""
                showToast("已更新 \(updated.issuerName)：\(updated.formattedBalance())\(segSuffix)")
            }
        } else if let delta = snapshot.signedDelta {
            if var (updated, _) = try? await repository.appendMileageDelta(
                accountID: accountID,
                signedDelta: delta,
                effectiveAt: Date(),
                source: inputSource,
                note: snapshot.summaryNote,
                sourceLabel: imageURLs.isEmpty ? "文本解析变动" : "截图识别变动"
            ) {
                if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil,
                   let withQual = try? await repository.updateMileageQualification(
                       accountID: accountID,
                       qualifyingSegments: snapshot.qualifyingSegments,
                       qualifyingMiles: snapshot.qualifyingMiles,
                       tierName: snapshot.tierName,
                       memberNumberMasked: snapshot.memberNumberMasked,
                       source: inputSource
                   ) {
                    updated = withQual
                }
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: inputSource
                   ) {
                    updated = withBatches
                }
                notifications.reconcileMileageExpiryReminders(for: updated)
                let sign = delta >= 0 ? "+" : ""
                showToast("已记录 \(updated.issuerName) \(sign)\(updated.formattedBalance(delta))")
            }
        } else if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil {
            if var updated = try? await repository.updateMileageQualification(
                accountID: accountID,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                source: inputSource
            ) {
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: inputSource,
                       replaceBatchesFromSameSource: inputSource == .screenshot
                   ) {
                    updated = withBatches
                }
                notifications.reconcileMileageExpiryReminders(for: updated)
                showToast("已更新 \(updated.issuerName)：\(updated.formattedSegments())")
            }
        } else if !snapshot.expiringBatches.isEmpty {
            if let updated = try? await repository.upsertParsedMileageExpiryBatches(
                snapshot.expiringBatches,
                accountID: accountID,
                source: inputSource,
                replaceBatchesFromSameSource: inputSource == .screenshot
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                showToast("已更新 \(updated.issuerName) \(snapshot.expiringBatches.count) 条到期批次")
            }
        }
        return snapshot
    }

    /// Refreshes mileage balance and expiry batches purely via `URLSession` using the device-local
    /// Keychain Token/Cookie credential captured during login (zero background WebView DOM scraping).
    @discardableResult
    public func silentRefreshMileageAccount(_ accountID: UUID, showToastFeedback: Bool = true) async -> Bool {
        let outcome = await runDirectRefreshForMileageAccount(accountID, showToastFeedback: showToastFeedback)
        if case .success = outcome {
            return true
        }
        return false
    }

    private func runDirectRefreshForMileageAccount(
        _ accountID: UUID,
        showToastFeedback: Bool
    ) async -> AirlineDirectAPIRefreshOutcome {
        guard let account = await repository.loadMileageAccount(id: accountID) else {
            return .failed("未找到该航司里程账户")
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
        let directOutcome = await AirlineMileageAPIClient.refreshDirectly(for: account)
        refreshAirlineCredentialCache()
        switch directOutcome {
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
                    note: "直连 API 刷新（\(endpointCount) 个接口 · \(elapsedMs)ms）",
                    sourceLabel: "直连 API 刷新"
                ) {
                    if hadPriorVerification, balance - previousVerified > 0.5 {
                        recentAPIMileageGainByAccountID[accountID] = balance - previousVerified
                    }
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    if showToastFeedback {
                        let segText = snapshot.qualifyingSegments != nil ? " · \(updated.formattedSegments())" : ""
                        showToast("已直连 API 刷新 \(updated.issuerName)：\(updated.formattedBalance())\(segText)（\(elapsedMs)ms）")
                    }
                    return directOutcome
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
                        showToast("已直连 API 更新 \(updated.issuerName)：\(updated.formattedSegments())（\(elapsedMs)ms）")
                    }
                    return directOutcome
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
                        showToast("已直连 API 更新 \(updated.issuerName) \(snapshot.expiringBatches.count) 条到期批次（\(elapsedMs)ms）")
                    }
                    return directOutcome
                }
            }
            return .failed("未能写入 \(account.issuerName) 刷新结果")

        case .tokenExpired(let reason):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
            if showToastFeedback { showToast(reason) }
            return directOutcome

        case .needsWebLogin(let reason):
            if showToastFeedback { showToast(reason) }
            return directOutcome

        case .failed(let msg):
            if showToastFeedback { showToast(msg) }
            return directOutcome
        }
    }

    /// Batch-refreshes all linked airline accounts sequentially via `AirlineMileageAPIClient`.
    /// When `onlyDue == true` (scheduled background ticks), only accounts whose credential has exceeded
    /// `settings.clampedMileageAutoRefreshIntervalHours` since `lastDirectRefreshAt` are queried.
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
            // Allow initial UI hydration and CloudKit startup to settle before the first due-check.
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                guard let self else { return }
                if self.settings.mileageAutoRefreshEnabled {
                    _ = await self.refreshAllLinkedMileageAccounts(onlyDue: true, showToastFeedback: false)
                }
                // Check every 30 minutes whether any airline credential has exceeded the configured interval.
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    public func stopMileageAutoRefreshLoop() {
        mileageAutoRefreshTask?.cancel()
        mileageAutoRefreshTask = nil
    }
}
