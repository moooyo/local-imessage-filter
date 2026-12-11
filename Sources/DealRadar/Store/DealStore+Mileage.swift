import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Computed Mileage Summaries

    public var totalTrackedMiles: Double {
        mileageAccounts.reduce(0) { $0 + $1.currentBalance }
    }

    public var mileageExpiringSoonAccountCount: Int {
        let now = Date()
        return mileageAccounts.filter { $0.expiringMiles(withinDays: 60, now: now) > 0 }.count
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
        selectedDestination = .activeCampaigns
        selectedDealID = dealID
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

    // MARK: - Multi-Source Auto Ingestion (Messages SMS + Screenshot AI + WebView Silent Refresh)

    /// Deterministic (<1ms) airline mileage SMS hook called non-exclusively from `DealStore+Scanning`.
    @discardableResult
    public func ingestMileageFromMessage(_ message: IncomingMessage) async -> Bool {
        guard let snapshot = AirlineMileageSMSExtractor.extractFromSMS(
            sender: message.sender,
            text: message.text,
            receivedAt: message.date
        ) else {
            return false
        }
        guard let (updated, mutated) = try? await repository.ingestAirlineMileageSMS(
            snapshot: snapshot,
            sourceMessageID: message.sourceMessageID,
            receivedAt: message.date,
            snippet: message.text
        ), mutated else {
            return false
        }
        notifications.reconcileMileageExpiryReminders(for: updated)
        return true
    }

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
                expiringBatches: snapshot.expiringBatches,
                replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                note: snapshot.summaryNote,
                sourceLabel: imageURLs.isEmpty ? "文本解析" : "截图识别"
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                showToast("已更新 \(updated.issuerName)：\(updated.formattedBalance())")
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

    /// Refreshes mileage balance and expiry batches directly via `URLSession` using the device-local
    /// Keychain Token/Cookie credential captured at login. Falls back to off-screen WebView only when
    /// no direct JSON API endpoint has been discovered for that airline yet.
    public func silentRefreshMileageAccount(_ accountID: UUID) async {
        guard let account = await repository.loadMileageAccount(id: accountID) else { return }
        refreshingMileageAccountID = accountID
        defer { refreshingMileageAccountID = nil }

        // 1. Primary path: zero-WebView direct URLSession API replay using Keychain token/cookie.
        let previousVerified = account.verifiedBalance
        let hadPriorVerification = (account.verifiedAsOf != nil)
        let directOutcome = await AirlineMileageAPIClient.refreshDirectly(for: account)
        switch directOutcome {
        case .success(let snapshot, let endpointCount, let elapsedMs):
            if let balance = snapshot.availableBalance {
                if let updated = try? await repository.appendMileageCheckpoint(
                    accountID: accountID,
                    balance: balance,
                    asOf: Date(),
                    source: .webview,
                    tierName: snapshot.tierName,
                    memberNumberMasked: snapshot.memberNumberMasked,
                    expiringBatches: snapshot.expiringBatches,
                    replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                    note: "直连 API 刷新（\(endpointCount) 个接口 · \(elapsedMs)ms）",
                    sourceLabel: "直连 API 刷新"
                ) {
                    if hadPriorVerification, balance - previousVerified > 0.5 {
                        recentAPIMileageGainByAccountID[accountID] = balance - previousVerified
                    }
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    showToast("已直连 API 刷新 \(updated.issuerName)：\(updated.formattedBalance())（\(elapsedMs)ms）")
                    return
                }
            } else if !snapshot.expiringBatches.isEmpty {
                if let updated = try? await repository.upsertParsedMileageExpiryBatches(
                    snapshot.expiringBatches,
                    accountID: accountID,
                    source: .webview,
                    replaceBatchesFromSameSource: true
                ) {
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    showToast("已直连 API 更新 \(updated.issuerName) \(snapshot.expiringBatches.count) 条到期批次（\(elapsedMs)ms）")
                    return
                }
            }

        case .tokenExpired(let reason):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
            showToast(reason)
            return

        case .needsWebLogin:
            // No Keychain API endpoints yet: if user previously linked via WebView (HTML-only portal),
            // allow one fallback pass; otherwise prompt interactive login to capture Token & API endpoints.
            guard account.sessionStatus == .active else {
                showToast("尚未保存 \(account.issuerName) 登录 Token 与接口，请先点击「登录并抓取」登录一次")
                return
            }

        case .failed(let msg):
            showToast(msg)
            return
        }

        // 2. Fallback path for HTML-only portals without XHR JSON endpoints yet.
        let outcome = await AirlineWebScraper.silentRefresh(for: account)
        switch outcome {
        case .captured(let payload):
            let snapshot = await aiAnalyzer.analyzeMileageSnapshot(
                account: account,
                text: payload.visibleText,
                interceptedJSONBlobs: payload.interceptedJSONBlobs,
                settings: settings
            )
            if let balance = snapshot.availableBalance {
                recordMileageCheckpoint(
                    accountID: accountID,
                    balance: balance,
                    asOf: Date(),
                    source: .webview,
                    tierName: snapshot.tierName,
                    memberNumberMasked: snapshot.memberNumberMasked,
                    expiringBatches: snapshot.expiringBatches,
                    replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                    note: snapshot.summaryNote.isEmpty ? "官网静默刷新" : snapshot.summaryNote,
                    sourceLabel: "官网静默刷新"
                )
            } else {
                try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
                showToast("页面已打开但未识别到余额，请点击「登录并抓取」核对页面")
            }
        case .sessionExpired(let reason):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
            showToast(reason)
        case .failed(let msg):
            showToast(msg)
        }
    }
}
