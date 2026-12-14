import Foundation

/// Outcome of a single airline mileage Direct API refresh orchestrated by `MileageOperationsService`.
public struct MileageDirectRefreshResult: Sendable {
    public let accountID: UUID
    public let outcome: AirlineDirectAPIRefreshOutcome
    public let updatedAccount: MileageAccount?
    public let mileageGain: Double?
    public let segmentGain: Double?
    public let toastMessage: String

    public init(
        accountID: UUID,
        outcome: AirlineDirectAPIRefreshOutcome,
        updatedAccount: MileageAccount? = nil,
        mileageGain: Double? = nil,
        segmentGain: Double? = nil,
        toastMessage: String
    ) {
        self.accountID = accountID
        self.outcome = outcome
        self.updatedAccount = updatedAccount
        self.mileageGain = mileageGain
        self.segmentGain = segmentGain
        self.toastMessage = toastMessage
    }
}

/// Shared cross-platform application service for Airline Mileage refresh, snapshot persistence,
/// and off-MainActor Keychain credential status caching. Eliminates verbatim duplication between
/// macOS `DealStore+Mileage` and iOS `IOSDealStore`.
///
/// Side effects (expiry notifications & WidgetKit snapshot refreshes) are handled reactively by
/// `DealRepositorySubscribers` on `.mileageAccountsChanged` — callers never trigger duplicate manual reconciles.
public final class MileageOperationsService: Sendable {
    public let repository: DealRepository
    public let aiPipeline: any OfferAIPipeline
    public let directClient: (any AirlineMileageDirectClient)?

    public init(
        repository: DealRepository,
        aiPipeline: any OfferAIPipeline,
        directClient: (any AirlineMileageDirectClient)? = nil
    ) {
        self.repository = repository
        self.aiPipeline = aiPipeline
        self.directClient = directClient
    }

    /// Queries Keychain off `@MainActor` to compute direct-API endpoint counts per canonical airline issuer.
    public func loadDirectAPIEndpointCounts(for accounts: [MileageAccount]) async -> [String: Int] {
        var issuers = Set(AirlineMileageCatalog.presets.map(\.issuerName))
        for account in accounts {
            let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: account.issuerName)?.canonicalName ?? account.issuerName
            issuers.insert(canonical)
        }
        let issuerList = Array(issuers)
        let client = self.directClient
        return await Task.detached(priority: .utility) {
            var counts: [String: Int] = [:]
            for issuer in issuerList {
                if let cred = KeychainService.loadAirlineCredential(for: issuer) {
                    let count = client?.directAPIEndpointCount(for: cred) ?? cred.endpoints.count
                    if count > 0 {
                        counts[issuer] = count
                    }
                }
            }
            return counts
        }.value
    }

    /// Runs OCR/AI mileage snapshot extraction on text or screenshot(s) and commits the resulting 4-branch update.
    public func analyzeAndApplySnapshot(
        accountID: UUID,
        text: String,
        imageURLs: [URL],
        settings: AppSettings,
        sourceLabelPrefix: String = ""
    ) async -> (snapshot: ParsedMileageSnapshot?, updated: MileageAccount?, toastMessage: String) {
        guard let account = await repository.loadMileageAccount(id: accountID) else {
            return (nil, nil, "未找到该航司里程账户")
        }
        let snapshot = await aiPipeline.analyzeMileageSnapshot(
            account: account,
            text: text,
            imageURLs: imageURLs,
            settings: settings
        )
        guard snapshot.hasUsefulData else {
            return (nil, nil, "未能从内容中识别出里程余额或到期批次")
        }
        let inputSource: MileageSyncSource = imageURLs.isEmpty ? .manual : .screenshot
        let applied = await applyParsedSnapshot(
            snapshot,
            to: accountID,
            source: inputSource,
            sourceLabelPrefix: sourceLabelPrefix
        )
        return (snapshot, applied.updated, applied.toastMessage)
    }

    /// Persists a `ParsedMileageSnapshot` across the four priority branches (balance checkpoint -> signed delta ->
    /// qualifying segments/miles -> expiry batches only) in one shared implementation.
    public func applyParsedSnapshot(
        _ snapshot: ParsedMileageSnapshot,
        to accountID: UUID,
        source: MileageSyncSource,
        sourceLabelPrefix: String = "",
        noteOverride: String? = nil,
        elapsedMs: Int? = nil,
        asOf: Date = Date()
    ) async -> (updated: MileageAccount?, toastMessage: String) {
        let labelBase = source == .webview
            ? "直连 API 刷新"
            : (source == .screenshot ? "\(sourceLabelPrefix)截图识别" : "\(sourceLabelPrefix)文本解析")
        let timingSuffix = elapsedMs.map { "（\($0)ms）" } ?? ""
        let effectiveNote = noteOverride ?? snapshot.summaryNote

        if let balance = snapshot.availableBalance {
            if let updated = try? await repository.appendMileageCheckpoint(
                accountID: accountID,
                balance: balance,
                asOf: asOf,
                source: source,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                expiringBatches: snapshot.expiringBatches,
                replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                note: effectiveNote,
                sourceLabel: labelBase
            ) {
                let segSuffix = snapshot.qualifyingSegments != nil ? " · \(updated.formattedSegments())" : ""
                let verb = source == .webview ? "已直连 API 刷新" : "已更新"
                return (updated, "\(verb) \(updated.issuerName)：\(updated.formattedBalance())\(segSuffix)\(timingSuffix)")
            }
        } else if let delta = snapshot.signedDelta {
            if var (updated, _) = try? await repository.appendMileageDelta(
                accountID: accountID,
                signedDelta: delta,
                effectiveAt: asOf,
                source: source,
                note: effectiveNote,
                sourceLabel: "\(labelBase)变动"
            ) {
                if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil,
                   let withQual = try? await repository.updateMileageQualification(
                       accountID: accountID,
                       qualifyingSegments: snapshot.qualifyingSegments,
                       qualifyingMiles: snapshot.qualifyingMiles,
                       tierName: snapshot.tierName,
                       memberNumberMasked: snapshot.memberNumberMasked,
                       source: source
                   ) {
                    updated = withQual
                }
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: source
                   ) {
                    updated = withBatches
                }
                let sign = delta >= 0 ? "+" : ""
                return (updated, "已记录 \(updated.issuerName) \(sign)\(updated.formattedBalance(delta))\(timingSuffix)")
            }
        } else if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil {
            if var updated = try? await repository.updateMileageQualification(
                accountID: accountID,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                source: source
            ) {
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: source,
                       replaceBatchesFromSameSource: source == .screenshot || source == .webview
                   ) {
                    updated = withBatches
                }
                let verb = source == .webview ? "已直连 API 更新" : "已更新"
                return (updated, "\(verb) \(updated.issuerName)：\(updated.formattedSegments())\(timingSuffix)")
            }
        } else if !snapshot.expiringBatches.isEmpty {
            if let updated = try? await repository.upsertParsedMileageExpiryBatches(
                snapshot.expiringBatches,
                accountID: accountID,
                source: source,
                replaceBatchesFromSameSource: source == .screenshot || source == .webview
            ) {
                let verb = source == .webview ? "已直连 API 更新" : "已更新"
                return (updated, "\(verb) \(updated.issuerName) \(snapshot.expiringBatches.count) 条到期批次\(timingSuffix)")
            }
        }

        return (nil, "未能写入里程更新结果")
    }

    /// Refreshes a single mileage account via `AirlineMileageAPIClient` and persists its snapshot + session status.
    public func refreshAccountDirectly(
        accountID: UUID,
        platformPrefix: String = "",
        credentialOverride: AirlineAuthSessionCredential? = nil
    ) async -> MileageDirectRefreshResult {
        guard let account = await repository.loadMileageAccount(id: accountID) else {
            return MileageDirectRefreshResult(
                accountID: accountID,
                outcome: .failed("未找到该航司里程账户"),
                toastMessage: "未找到该航司里程账户"
            )
        }

        let previousVerified = account.verifiedBalance
        let previousSegments = account.qualifyingSegments
        let hadPriorVerification = (account.verifiedAsOf != nil)

        guard let directClient else {
            return MileageDirectRefreshResult(
                accountID: accountID,
                outcome: .needsWebLogin(reason: "当前运行环境未注入航司直连刷新模块"),
                toastMessage: "当前运行环境未注入航司直连刷新模块"
            )
        }

        let directOutcome = await directClient.refreshDirectly(
            for: account,
            credentialOverride: credentialOverride
        )
        switch directOutcome {
        case .success(let snapshot, let endpointCount, let elapsedMs):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .active)

            var segGain: Double?
            if let newSeg = snapshot.qualifyingSegments,
               (hadPriorVerification || previousSegments > 0),
               newSeg - previousSegments > 0.05 {
                segGain = newSeg - previousSegments
            }

            let notePrefix = platformPrefix.isEmpty ? "直连 API 刷新" : "\(platformPrefix) 直连 API 刷新"
            let applied = await applyParsedSnapshot(
                snapshot,
                to: accountID,
                source: .webview,
                noteOverride: "\(notePrefix)（\(endpointCount) 个接口 · \(elapsedMs)ms）",
                elapsedMs: elapsedMs
            )

            var mileGain: Double?
            if let balance = snapshot.availableBalance, hadPriorVerification, balance - previousVerified > 0.5 {
                mileGain = balance - previousVerified
            }

            if let updated = applied.updated {
                return MileageDirectRefreshResult(
                    accountID: accountID,
                    outcome: directOutcome,
                    updatedAccount: updated,
                    mileageGain: mileGain,
                    segmentGain: segGain,
                    toastMessage: applied.toastMessage
                )
            }
            return MileageDirectRefreshResult(
                accountID: accountID,
                outcome: .failed("未能写入 \(account.issuerName) 刷新结果"),
                toastMessage: "未能写入 \(account.issuerName) 刷新结果"
            )

        case .tokenExpired(let reason):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
            return MileageDirectRefreshResult(accountID: accountID, outcome: directOutcome, toastMessage: reason)

        case .needsWebLogin(let reason):
            return MileageDirectRefreshResult(accountID: accountID, outcome: directOutcome, toastMessage: reason)

        case .failed(let msg):
            return MileageDirectRefreshResult(accountID: accountID, outcome: directOutcome, toastMessage: msg)
        }
    }

    /// Batch-refreshes all linked airline accounts (optionally filtering strictly to credentials past `intervalHours`).
    public func refreshAllLinkedAccounts(
        onlyDue: Bool,
        intervalHours: Int,
        platformPrefix: String = "",
        onAccountStarting: (@Sendable (UUID) async -> Void)? = nil,
        onAccountFinished: (@Sendable (MileageDirectRefreshResult) async -> Void)? = nil
    ) async -> MileageBatchRefreshSummary {
        let accounts = (try? await repository.loadMileageAccounts()) ?? []
        let now = Date()

        guard let directClient else {
            return MileageBatchRefreshSummary(skippedCount: accounts.count)
        }

        // Filter due accounts off MainActor so Keychain reads never stall UI, and forward the
        // loaded credential into `refreshAccountDirectly` to avoid reading Keychain a second time.
        let dueDecision: [(account: MileageAccount, credential: AirlineAuthSessionCredential?)] = await Task.detached(priority: .utility) {
            accounts.map { acc in
                guard let cred = KeychainService.loadAirlineCredential(for: acc.issuerName),
                      directClient.directAPIEndpointCount(for: cred) > 0 else {
                    return (acc, nil)
                }
                if onlyDue && !directClient.isDueForScheduledRefresh(credential: cred, intervalHours: intervalHours, now: now) {
                    return (acc, nil)
                }
                return (acc, cred)
            }
        }.value

        var attempted = 0
        var succeeded = 0
        var expired = 0
        var failed = 0
        var skipped = 0

        for item in dueDecision {
            if Task.isCancelled { break }
            guard let credential = item.credential else {
                skipped += 1
                continue
            }
            attempted += 1
            await onAccountStarting?(item.account.id)
            let result = await refreshAccountDirectly(
                accountID: item.account.id,
                platformPrefix: platformPrefix,
                credentialOverride: credential
            )
            await onAccountFinished?(result)
            switch result.outcome {
            case .success: succeeded += 1
            case .tokenExpired: expired += 1
            case .needsWebLogin: skipped += 1
            case .failed: failed += 1
            }
        }

        return MileageBatchRefreshSummary(
            attemptedCount: attempted,
            succeededCount: succeeded,
            expiredCount: expired,
            failedCount: failed,
            skippedCount: skipped
        )
    }
}
