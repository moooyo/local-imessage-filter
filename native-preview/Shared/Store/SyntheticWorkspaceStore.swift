import DealRadarCore
import Foundation
import Observation

/// `@Observable` adapter implementing `RewardsWorkspaceContract` on top of real `DealRadarCore`
/// commands against a strictly synthetic, disposable `DatabaseContainer(inMemory: true)`.
@MainActor
@Observable
public final class SyntheticWorkspaceStore: RewardsWorkspaceContract {
    public let capabilities: WorkspaceDeviceCapabilities
    public let referenceDate: CivilDate

    public private(set) var holdings: [HoldingRecord] = []
    public private(set) var activeToast: WorkspaceToast?

    private var profile = UserProfileRecord(catalogInitialized: true)
    private var offers: [OfferRecord] = []
    private var participations: [ParticipationRecord] = []
    private var entitlements: [EntitlementRecord] = []
    private var pendingSources: [SourceRecord] = []

    @ObservationIgnored private var offerRepo: OfferRepository
    @ObservationIgnored private var walletRepo: WalletRepository
    @ObservationIgnored private var sourceRepo: SourceRepository
    @ObservationIgnored private let searchEngine = LocalSearchEngine()
    @ObservationIgnored private let catalog = SyntheticWorkspaceFixtures.makeDisplayCatalog()
    @ObservationIgnored private var consumedUndoIds: Set<String> = []
    @ObservationIgnored private var mutationSequence: Int = 0

    private let previewZone = TimeZone(identifier: "Asia/Shanghai")!
    private var previewInstant: Date { referenceDate.date(in: previewZone.identifier, hour: 10, minute: 15)! }
    private var manualOrigin: EntitlementOrigin { capabilities.isMac ? .manualMac : .manualIphone }

    public init(capabilities: WorkspaceDeviceCapabilities) {
        self.capabilities = capabilities
        self.referenceDate = SyntheticWorkspaceFixtures.referenceDate
        (offerRepo, walletRepo, sourceRepo) = Self.makeSeededRepositories()
        reload()
    }

    internal init(capabilities: WorkspaceDeviceCapabilities, container: DatabaseContainer) {
        self.capabilities = capabilities
        self.referenceDate = SyntheticWorkspaceFixtures.referenceDate
        self.offerRepo = OfferRepository(container: container)
        self.walletRepo = WalletRepository(container: container)
        self.sourceRepo = SourceRepository(container: container)
        reload()
    }

    // MARK: - Read Projections

    public func institutionGroups() -> [InstitutionSidebarGroup] {
        func items(_ keys: [String]) -> [InstitutionSidebarItem] {
            keys.compactMap { key in
                guard let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) else { return nil }
                let count = offers.filter {
                    OfferVisibility.includes($0, scope: .discovery, holdings: holdings, catalogInitialized: profile.catalogInitialized, now: previewInstant)
                        && IssuerRegistry.canonicalKey(for: $0.issuer) == key
                }.count
                return InstitutionSidebarItem(key: known.key, name: known.canonicalName, domain: known.domain, offerCount: count)
            }
        }
        return [
            InstitutionSidebarGroup(id: "banks", title: "我的银行", items: items(["cmb", "bocom", "ccb", "icbc"])),
            InstitutionSidebarGroup(id: "payments", title: "支付平台", items: items(["wechatpay", "alipay"])),
            InstitutionSidebarGroup(id: "airlines", title: "我的航司", items: items(["cathaypacific"])),
        ]
    }

    public func discoveryOffers(
        scope: DiscoveryScope, institutionKey: String?, includeIneligible: Bool, searchQuery: String
    ) -> [OfferSummary] {
        let tokens: [SearchTokenFilter] = institutionKey.flatMap { key in
            guard !key.isEmpty else { return nil }
            let name = IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName ?? key
            return [.issuer(name)]
        } ?? []

        return searchEngine.search(
            query: searchQuery, tokens: tokens, scope: scope == .favorites ? .favorites : .discovery,
            holdings: holdings, catalogInitialized: profile.catalogInitialized, includeIneligible: includeIneligible, now: previewInstant
        ).map { hit in
            let offer = hit.offer
            let meta = catalog.offerMeta[offer.id]
            let part = activeParticipation(for: offer.id)
            return OfferSummary(
                offer: offer,
                fitStatus: FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: profile.catalogInitialized),
                conditionSummary: meta?.conditionSummary ?? offer.path ?? "",
                deadlineDisplay: meta?.deadlineDisplay ?? offer.deadline ?? "长期有效",
                isTracked: part?.trackingEnabled == true,
                openOccurrence: makeOpenOccurrence(for: offer, participation: part)
            )
        }
    }

    public func offerDetail(offerId: String) -> OfferDetailProjection? {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else { return nil }
        let meta = catalog.offerMeta[offer.id]
        let part = activeParticipation(for: offer.id)
        return OfferDetailProjection(
            offer: offer,
            fitStatus: FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: profile.catalogInitialized),
            matchedHoldingsSummary: meta?.matchedHoldingsSummary ?? "待补充卡片信息",
            eligibilityExplanation: meta?.eligibilityExplanation ?? "根据当前已录入卡片自动判断。",
            conditionSummary: meta?.conditionSummary ?? "",
            deadlineDisplay: meta?.deadlineDisplay ?? offer.deadline ?? "以官方说明为准",
            periodDisplay: meta?.periodDisplay ?? "当期",
            isTracked: part?.trackingEnabled == true,
            reminderLevel: part?.reminderLevel ?? .off,
            openOccurrence: makeOpenOccurrence(for: offer, participation: part),
            officialEvidence: offer.evidence.filter { $0.kind == .official },
            communityEvidence: offer.evidence.filter { $0.kind == .community }
        )
    }

    public func trackedCampaigns(filter: TrackingStatusFilter) -> [TrackedCampaignRow] {
        offers.compactMap { offer -> (OfferRecord, ParticipationRecord)? in
            guard offer.deletedAt == nil, let part = activeParticipation(for: offer.id), part.trackingEnabled else { return nil }
            return (offer, part)
        }
        .sorted { lhs, rhs in
            let l = lhs.0.trackedAt ?? lhs.1.createdAt
            let r = rhs.0.trackedAt ?? rhs.1.createdAt
            return l != r ? l > r : lhs.0.id < rhs.0.id
        }
        .compactMap { offer, part in
            let headline = BalanceCalculator.headlineProgressSnapshot(from: part.logs)
            let open = makeOpenOccurrence(for: offer, participation: part)
            let (statusText, category) = classifyTrackingStatus(participation: part, headline: headline, openOccurrence: open)
            guard filter == .all || category == filter else { return nil }
            return TrackedCampaignRow(
                offer: offer, currentParticipation: part,
                periodLabel: catalog.offerMeta[offer.id]?.periodDisplay ?? part.periodKey,
                statusText: statusText, statusCategory: category,
                headlineProgress: headline, priorPeriodNote: catalog.priorPeriodNotes[offer.id], openOccurrence: open
            )
        }
    }

    public func walletCardGroups() -> [WalletHoldingGroup] {
        var groups = holdings
            .filter { $0.active && ($0.kind == .card || $0.kind == .account) }
            .map { holding in
                WalletHoldingGroup(
                    id: holding.id, holding: holding,
                    title: "\(holding.name)\(holding.last4.map { " · \($0)" } ?? "")",
                    subtitle: [holding.institution, holding.region].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    rows: entitlements.filter { $0.linkedHoldingIds.contains(holding.id) }
                        .map { makeWalletRow(for: $0, contextHoldingId: holding.id) }
                )
            }
        let independent = entitlements.filter { $0.linkedHoldingIds.isEmpty }
        if !independent.isEmpty {
            groups.append(WalletHoldingGroup(
                id: "independent", holding: nil, title: "独立权益", subtitle: "未绑定特定卡片或账户",
                rows: independent.map { makeWalletRow(for: $0, contextHoldingId: nil) }
            ))
        }
        return groups
    }

    public func walletSummaryMetrics() -> WalletSummaryMetrics {
        WalletSummaryMetrics(
            deduplicatedPoolPoints: BalanceCalculator.deduplicatedTotalBalance(
                for: entitlements.filter { $0.family == .allowancePool }, unit: .points
            ),
            availableVoucherCount: entitlements.filter { $0.family == .voucherInstance && $0.state == .available }.count,
            redeemableMiles: BalanceCalculator.deduplicatedTotalBalance(
                for: entitlements.filter { $0.family == .pointsMilesAccount }, unit: .miles
            ),
            linkedCardCount: holdings.filter { $0.active && ($0.kind == .card || $0.kind == .account) }.count
        )
    }

    public func entitlementDetail(entitlementId: String, contextHoldingId: String?) -> EntitlementDetailProjection? {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else { return nil }
        return EntitlementDetailProjection(
            entitlement: item,
            contextHoldingId: contextHoldingId,
            linkedHoldings: holdings.filter { item.linkedHoldingIds.contains($0.id) },
            remainingBalance: item.family == .voucherInstance ? nil : BalanceCalculator.remainingBalance(from: item.logs),
            activeLogs: item.logs.filter { $0.deletedAt == nil }.sorted { EntitlementLogEntry.chronological($1, $0) },
            linkedOfferTitle: item.linkedOfferId.flatMap { oid in offers.first(where: { $0.id == oid })?.title }
        )
    }

    public func pendingReceipts() -> [SyntheticPendingReceipt] {
        guard capabilities.canConfirmReceipts else { return [] }
        var poolReceipts: [SyntheticPendingReceipt] = []
        var campaignReceipts: [SyntheticPendingReceipt] = []

        func project(_ item: PendingFactItem, source: SourceRecord, target: ReceiptTargetKind) -> SyntheticPendingReceipt {
            let meta = catalog.receiptMeta[item.id]
            let defaultHeadline: String
            switch target {
            case .sharedPoolBalanceCheckpoint:
                defaultHeadline = "\(item.fact.issuer) · 待核对余额回执"
            case .sharedPoolUsage:
                defaultHeadline = "\(item.fact.issuer) · 待核对核销回执"
            case .campaignCandidates:
                defaultHeadline = "\(item.fact.issuer) · 待核对回执"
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
        let summary = PendingActionPlanner.plan(
            offers: offers, participations: participations, entitlements: entitlements,
            sourcesWithPendingFacts: pendingSources, holdings: holdings, profile: profile,
            device: capabilities.canConfirmReceipts ? .mac : .iphone,
            now: previewInstant, localTimeZone: previewZone
        )
        var deadlines: [PreviewPendingItem] = [], expiries: [PreviewPendingItem] = []
        for item in summary.items {
            let day = "\(item.localDate.month)/\(item.localDate.day)"
            switch item.identity {
            case .trackedOccurrence(let slot):
                deadlines.append(PreviewPendingItem(
                    eventIdentity: item.identity, kind: .trackedDeadline(offerId: slot.offerID),
                    title: item.title, subtitle: item.detail, dueDisplay: day
                ))
            case .walletExpiry, .airlineValidity:
                expiries.append(PreviewPendingItem(
                    eventIdentity: item.identity, kind: .expiringEntitlement(entitlementId: item.identity.targetRecordID),
                    title: item.title, subtitle: item.detail, dueDisplay: day
                ))
            case .pendingFactConfirmation, .overduePayoutCheck:
                continue
            }
        }
        return PendingProjection(
            badgeCount: summary.badgeCount,
            receipts: pendingReceipts(),
            deadlineItems: deadlines,
            expiryItems: expiries
        )
    }

    // MARK: - Write API (Real DealRadarCore Commands)

    @discardableResult
    public func toggleFavorite(offerId: String) -> TargetedUndoToken? {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }),
              let updated = try? offerRepo.setFavorite(offerId: offerId, isFavorite: !offer.isFavorite, now: nextTimestamp()) else {
            return nil
        }
        reload()
        let token = TargetedUndoToken(kind: .favoriteToggle(offerId: offerId, previousValue: offer.isFavorite))
        activeToast = WorkspaceToast(message: updated.isFavorite ? "已加入收藏" : "已取消收藏", undoToken: token)
        return token
    }

    @discardableResult
    public func toggleTracking(offerId: String) -> TargetedUndoToken? {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else { return nil }
        let existing = activeParticipation(for: offerId)
        let periodKey = existing?.periodKey ?? catalog.offerMeta[offerId]?.periodKey ?? "2026-12"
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

        reload()
        let token = TargetedUndoToken(kind: .trackingToggle(
            offerId: offerId, periodKey: periodKey, subjectHoldingId: holdingId,
            existedBefore: existing != nil, previousTrackingEnabled: prevEnabled, previousReminderLevel: prevReminder
        ))
        activeToast = WorkspaceToast(message: prevEnabled ? "已停止跟踪" : "已加入跟踪（提醒默认关闭）", undoToken: token)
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

        reload()
        let token = TargetedUndoToken(kind: .occurrenceConfirmation(identity: identity, previousEnrollmentState: base.enrollmentState))
        let label = catalog.offerMeta[identity.offerID]?.periodDisplay ?? identity.periodKey
        activeToast = WorkspaceToast(message: "已记录「\(label)」报名", undoToken: token)
        return token
    }

    @discardableResult
    public func deductSharedPool(entitlementId: String, minorUnits: Int64) throws -> TargetedUndoToken {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应共享权益。")
        }
        guard item.family == .allowancePool, let unit = BalanceCalculator.remainingBalance(from: item.logs)?.unit else {
            throw WorkspaceWriteError.invalidQuantity("仅共享额度支持按数量扣减。")
        }
        let (updated, token) = try recordManualUse(
            entitlementId: entitlementId, deltaMinorUnits: minorUnits > 0 ? -minorUnits : 0,
            unit: unit, errorMessage: "扣减数量无效或超出剩余余额。"
        )
        let remainder = BalanceCalculator.remainingBalance(from: updated.logs)?.formattedString ?? "0"
        activeToast = WorkspaceToast(message: "共享池已扣减，剩余 \(remainder)", undoToken: token)
        return token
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

    @discardableResult
    public func confirmReceipt(receiptId: String, choice: ReceiptConfirmationChoice) throws -> TargetedUndoToken? {
        guard capabilities.canConfirmReceipts else {
            throw WorkspaceWriteError.unsupportedOnDevice("待核对回执仅支持在 Mac 上确认。")
        }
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
        }

        if reverted {
            reload()
            consumedUndoIds.insert(token.id)
            activeToast = WorkspaceToast(message: "已撤销刚才的操作", undoToken: nil)
        }
        return reverted
    }

    public func dismissToast() { activeToast = nil }

    public func resetSyntheticLibrary() {
        (offerRepo, walletRepo, sourceRepo) = Self.makeSeededRepositories()
        consumedUndoIds = []
        mutationSequence = 0
        reload()
        activeToast = WorkspaceToast(message: "已重置为初始合成示例数据")
    }

    // MARK: - Private Helpers

    private static func makeSeededRepositories() -> (OfferRepository, WalletRepository, SourceRepository) {
        do {
            let container = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: container)
            let walletRepo = WalletRepository(container: container)
            let sourceRepo = SourceRepository(container: container)
            try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)
            return (offerRepo, walletRepo, sourceRepo)
        } catch {
            fatalError("Failed to initialize synthetic in-memory preview database: \(error)")
        }
    }

    internal func reload() {
        holdings = (try? walletRepo.fetchHoldings(activeOnly: true)) ?? []
        profile = (try? walletRepo.fetchUserProfile()) ?? UserProfileRecord(catalogInitialized: true)
        if let current = try? offerRepo.fetchActiveOffers(), current != offers {
            offers = current
            searchEngine.rebuild(with: current)
        }
        participations = (try? walletRepo.fetchParticipations()) ?? []
        entitlements = (try? walletRepo.fetchActiveEntitlements()) ?? []
        pendingSources = (try? sourceRepo.fetchSourcesWithPendingFacts()) ?? []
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
        reload()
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

    private func activeParticipation(for offerId: String) -> ParticipationRecord? {
        if let period = catalog.offerMeta[offerId]?.periodKey,
           let exact = participations.first(where: { $0.offerId == offerId && $0.periodKey == period }) {
            return exact
        }
        return participations.first(where: { $0.offerId == offerId })
    }

    private func makeOpenOccurrence(for offer: OfferRecord, participation: ParticipationRecord?) -> OpenOccurrenceSummary? {
        guard let participation, participation.trackingEnabled, offer.planningRules?.enrollmentMode == .manual else { return nil }
        guard let identity = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer], participations: [participation], holdings: holdings, profile: profile,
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
        participation: ParticipationRecord, headline: ProgressSnapshot?, openOccurrence: OpenOccurrenceSummary?
    ) -> (String, TrackingStatusFilter) {
        if let openOccurrence, openOccurrence.canConfirmNow { return ("待报名 · \(openOccurrence.deadlineLabel)", .needsEnrollment) }
        if headline?.isAchieved == true { return ("已达标 · 待领取", .claimable) }
        if openOccurrence?.enrollmentState == .enrolled || participation.enrollmentState == .enrolled {
            return (headline?.label ?? "已报名 · 进行中", .inProgress)
        }
        return ("跟踪中", .inProgress)
    }

    private func makeWalletRow(for item: EntitlementRecord, contextHoldingId: String?) -> WalletEntitlementRow {
        let balance = item.family == .voucherInstance ? nil : BalanceCalculator.remainingBalance(from: item.logs)
        let latestLog = item.logs.filter { $0.deletedAt == nil }.max(by: EntitlementLogEntry.chronological)
        let latestChangeText: String? = latestLog.map { log in
            let qty = ScaledQuantity(minorUnits: abs(log.deltaMinorUnits), unit: log.unit).formattedString
            switch log.kind {
            case .use: return "最近扣减 −\(qty)"
            case .grant: return "最近发放 +\(qty)"
            case .balanceCheckpoint: return "官方余额 \(qty)"
            case .calibration: return "手动校准 \(qty)"
            }
        }
        return WalletEntitlementRow(
            entitlement: item, contextHoldingId: contextHoldingId, balance: balance,
            displayValue: balance?.formattedString ?? item.valueDisplay,
            sharedCardCount: item.linkedHoldingIds.count,
            latestChangeText: latestChangeText,
            expiryDisplay: item.expiresAt.flatMap(CivilDate.init(isoString:)).map { "\($0.month)/\($0.day) 到期" }
        )
    }

    private func mapCoreError(_ error: Error, defaultMessage: String) -> WorkspaceWriteError {
        if let writeError = error as? WorkspaceWriteError { return writeError }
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
        mutationSequence += 1
        let seconds = 10 + mutationSequence
        return String(format: "2026-12-18T02:%02d:%02dZ", (45 + seconds / 60) % 60, seconds % 60)
    }
}
