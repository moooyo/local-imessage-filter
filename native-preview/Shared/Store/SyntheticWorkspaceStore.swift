import DealRadarCore
import Foundation
import Observation

/// In-memory `@Observable` implementation of `RewardsWorkspaceContract` backed strictly
/// by synthetic `DealRadarCore` records.
@MainActor
@Observable
public final class SyntheticWorkspaceStore: RewardsWorkspaceContract {
    public let capabilities: WorkspaceDeviceCapabilities
    public let referenceDate: CivilDate

    public private(set) var holdings: [HoldingRecord]
    private var offers: [OfferRecord]
    private var participations: [ParticipationRecord]
    private var entitlements: [EntitlementRecord]
    private var pendingReceiptQueue: [SyntheticPendingReceipt]
    private var resolvedReceiptsById: [String: (receipt: SyntheticPendingReceipt, originalIndex: Int)] = [:]
    private var offerMeta: [String: SyntheticWorkspaceFixtures.OfferDisplayMeta]
    private var priorPeriodNotes: [String: PriorPeriodInlineNote]
    private var trackingOrder: [String]
    private var consumedUndoIds: Set<String> = []
    private var mutationSequence: Int = 0

    public private(set) var activeToast: WorkspaceToast?

    public init(capabilities: WorkspaceDeviceCapabilities) {
        self.capabilities = capabilities
        self.referenceDate = SyntheticWorkspaceFixtures.referenceDate
        let initial = SyntheticWorkspaceFixtures.makeInitialSnapshot()
        self.holdings = initial.holdings
        self.offers = initial.offers
        self.participations = initial.participations
        self.entitlements = initial.entitlements
        self.pendingReceiptQueue = initial.pendingReceipts
        self.offerMeta = initial.offerMeta
        self.priorPeriodNotes = initial.priorPeriodNotes
        self.trackingOrder = initial.trackingOrder
    }

    // MARK: - Read API

    public func institutionGroups() -> [InstitutionSidebarGroup] {
        let bankKeys = ["cmb", "bocom", "ccb", "icbc"]
        let paymentKeys = ["wechatpay", "alipay"]
        let airlineKeys = ["cathaypacific"]

        func buildItems(for keys: [String]) -> [InstitutionSidebarItem] {
            keys.compactMap { key in
                guard let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) else { return nil }
                let count = offers.filter {
                    $0.deletedAt == nil && IssuerRegistry.canonicalKey(for: $0.issuer) == key
                }.count
                return InstitutionSidebarItem(
                    key: known.key,
                    name: known.canonicalName,
                    domain: known.domain,
                    offerCount: count
                )
            }
        }

        return [
            InstitutionSidebarGroup(id: "banks", title: "我的银行", items: buildItems(for: bankKeys)),
            InstitutionSidebarGroup(id: "payments", title: "支付平台", items: buildItems(for: paymentKeys)),
            InstitutionSidebarGroup(id: "airlines", title: "我的航司", items: buildItems(for: airlineKeys)),
        ]
    }

    public func discoveryOffers(
        scope: DiscoveryScope,
        institutionKey: String?,
        includeIneligible: Bool,
        searchQuery: String
    ) -> [OfferSummary] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryTokens = expandedSearchTokens(from: trimmedQuery)

        return offers.compactMap { offer -> OfferSummary? in
            guard offer.deletedAt == nil else { return nil }
            if scope == .favorites && !offer.isFavorite { return nil }
            if let institutionKey, !institutionKey.isEmpty {
                if IssuerRegistry.canonicalKey(for: offer.issuer) != institutionKey {
                    return nil
                }
            }

            let fit = evaluateFit(for: offer)
            if !includeIneligible && scope == .discovery && fit == .ineligible {
                return nil
            }

            let meta = offerMeta[offer.id]
            if !queryTokens.isEmpty {
                let haystack = [
                    offer.title,
                    offer.benefit,
                    offer.issuer,
                    offer.canonicalIssuer,
                    meta?.conditionSummary ?? "",
                    offer.entityKeys.joined(separator: " "),
                    IssuerRegistry.aliases(for: offer.issuer).joined(separator: " "),
                ]
                .joined(separator: " ")
                .lowercased()

                let matchesAll = queryTokens.allSatisfy { alternatives in
                    alternatives.contains { haystack.contains($0) }
                }
                if !matchesAll { return nil }
            }

            let participation = activeParticipation(for: offer.id)
            return OfferSummary(
                offer: offer,
                fitStatus: fit,
                conditionSummary: meta?.conditionSummary ?? offer.path ?? "",
                deadlineDisplay: meta?.deadlineDisplay ?? offer.deadline ?? "长期有效",
                isTracked: participation?.trackingEnabled == true,
                openOccurrence: makeOpenOccurrence(for: offer, participation: participation)
            )
        }
    }

    public func offerDetail(offerId: String) -> OfferDetailProjection? {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            return nil
        }
        let fit = evaluateFit(for: offer)
        let meta = offerMeta[offer.id]
        let participation = activeParticipation(for: offer.id)
        let official = offer.evidence.filter { $0.kind == .official }
        let community = offer.evidence.filter { $0.kind == .community }

        return OfferDetailProjection(
            offer: offer,
            fitStatus: fit,
            matchedHoldingsSummary: meta?.matchedHoldingsSummary ?? "待补充卡片信息",
            eligibilityExplanation: meta?.eligibilityExplanation ?? "根据当前已录入卡片自动判断。",
            conditionSummary: meta?.conditionSummary ?? "",
            deadlineDisplay: meta?.deadlineDisplay ?? offer.deadline ?? "以官方说明为准",
            periodDisplay: meta?.periodDisplay ?? "当期",
            isTracked: participation?.trackingEnabled == true,
            reminderLevel: participation?.reminderLevel ?? .off,
            openOccurrence: makeOpenOccurrence(for: offer, participation: participation),
            officialEvidence: official,
            communityEvidence: community
        )
    }

    public func trackedCampaigns(filter: TrackingStatusFilter) -> [TrackedCampaignRow] {
        var rows: [TrackedCampaignRow] = []

        for offerId in trackingOrder {
            guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }),
                  let participation = activeParticipation(for: offerId),
                  participation.trackingEnabled else {
                continue
            }

            let meta = offerMeta[offerId]
            let headline = BalanceCalculator.headlineProgressSnapshot(from: participation.logs)
            let openOccurrence = makeOpenOccurrence(for: offer, participation: participation)
            let (statusText, category) = classifyTrackingStatus(
                offer: offer,
                participation: participation,
                headline: headline,
                openOccurrence: openOccurrence
            )

            if filter != .all && category != filter {
                continue
            }

            rows.append(
                TrackedCampaignRow(
                    offer: offer,
                    currentParticipation: participation,
                    periodLabel: meta?.periodDisplay ?? participation.periodKey,
                    statusText: statusText,
                    statusCategory: category,
                    headlineProgress: headline,
                    priorPeriodNote: priorPeriodNotes[offerId],
                    openOccurrence: openOccurrence
                )
            )
        }
        return rows
    }

    public func walletCardGroups() -> [WalletHoldingGroup] {
        let activeHoldings = holdings.filter { $0.active && ($0.kind == .card || $0.kind == .account) }
        let liveEntitlements = entitlements.filter { $0.deletedAt == nil }

        var groups: [WalletHoldingGroup] = activeHoldings.map { holding in
            let matching = liveEntitlements.filter { $0.linkedHoldingIds.contains(holding.id) }
            let rows = matching.map { makeWalletRow(for: $0, contextHoldingId: holding.id) }
            let suffix = holding.last4.map { " · \($0)" } ?? ""
            let subtitleParts = [
                holding.institution,
                holding.region,
            ].compactMap { $0 }.filter { !$0.isEmpty }

            return WalletHoldingGroup(
                id: holding.id,
                holding: holding,
                title: "\(holding.name)\(suffix)",
                subtitle: subtitleParts.joined(separator: " · "),
                rows: rows
            )
        }

        let independent = liveEntitlements.filter { $0.linkedHoldingIds.isEmpty }
        if !independent.isEmpty {
            groups.append(
                WalletHoldingGroup(
                    id: "independent",
                    holding: nil,
                    title: "独立权益",
                    subtitle: "未绑定特定卡片或账户",
                    rows: independent.map { makeWalletRow(for: $0, contextHoldingId: nil) }
                )
            )
        }

        return groups
    }

    public func walletSummaryMetrics() -> WalletSummaryMetrics {
        let live = entitlements.filter { $0.deletedAt == nil }
        let pools = live.filter { $0.family == .allowancePool }
        let milesAccounts = live.filter { $0.family == .pointsMilesAccount }
        let availableVouchers = live.filter { $0.family == .voucherInstance && $0.state == .available }
        let activeCards = holdings.filter { $0.active && ($0.kind == .card || $0.kind == .account) }

        return WalletSummaryMetrics(
            deduplicatedPoolPoints: BalanceCalculator.deduplicatedTotalBalance(for: pools, unit: .points),
            availableVoucherCount: availableVouchers.count,
            redeemableMiles: BalanceCalculator.deduplicatedTotalBalance(for: milesAccounts, unit: .miles),
            linkedCardCount: activeCards.count
        )
    }

    public func entitlementDetail(
        entitlementId: String,
        contextHoldingId: String?
    ) -> EntitlementDetailProjection? {
        guard let item = entitlements.first(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            return nil
        }
        let linked = holdings.filter { item.linkedHoldingIds.contains($0.id) }
        let activeLogs = item.logs
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt > rhs.effectiveAt }
                return lhs.createdAt > rhs.createdAt
            }
        let linkedOfferTitle = item.linkedOfferId.flatMap { oid in
            offers.first(where: { $0.id == oid })?.title
        }

        return EntitlementDetailProjection(
            entitlement: item,
            contextHoldingId: contextHoldingId,
            linkedHoldings: linked,
            remainingBalance: BalanceCalculator.remainingBalance(from: item.logs),
            activeLogs: activeLogs,
            linkedOfferTitle: linkedOfferTitle
        )
    }

    public func pendingReceipts() -> [SyntheticPendingReceipt] {
        guard capabilities.canConfirmReceipts else { return [] }
        return pendingReceiptQueue
    }

    private let previewZone = TimeZone(identifier: "Asia/Shanghai")!
    private var previewInstant: Date { referenceDate.date(in: previewZone.identifier, hour: 10, minute: 15)! }

    public func pendingProjection() -> PendingProjection {
        let summary = PendingActionPlanner.plan(
            offers: offers, participations: participations, entitlements: entitlements,
            holdings: holdings, profile: .init(catalogInitialized: true),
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
            case .pendingFactConfirmation, .overduePayoutCheck: continue
            }
        }
        return PendingProjection(receipts: pendingReceipts(), deadlineItems: deadlines, expiryItems: expiries)
    }

    // MARK: - Write API

    @discardableResult
    public func toggleFavorite(offerId: String) -> TargetedUndoToken? {
        guard let index = offers.firstIndex(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            return nil
        }
        let previous = offers[index].isFavorite
        offers[index].isFavorite = !previous
        let token = TargetedUndoToken(kind: .favoriteToggle(offerId: offerId, previousValue: previous))
        presentToast(
            message: offers[index].isFavorite ? "已加入收藏" : "已取消收藏",
            undoToken: token
        )
        return token
    }

    @discardableResult
    public func toggleTracking(offerId: String) -> TargetedUndoToken? {
        guard let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
            return nil
        }
        let periodKey = offerMeta[offerId]?.periodKey ?? "2026-12"

        if let pIdx = participations.firstIndex(where: { $0.offerId == offerId && $0.periodKey == periodKey }) {
            let prevEnabled = participations[pIdx].trackingEnabled
            let prevReminder = participations[pIdx].reminderLevel
            let nextEnabled = !prevEnabled
            participations[pIdx].trackingEnabled = nextEnabled
            // Newly enabled tracking starts with reminders off per spec.
            participations[pIdx].reminderLevel = .off

            if nextEnabled {
                trackingOrder.removeAll { $0 == offerId }
                trackingOrder.insert(offerId, at: 0)
            }

            let token = TargetedUndoToken(
                kind: .trackingToggle(
                    offerId: offerId,
                    periodKey: periodKey,
                    existedBefore: true,
                    previousTrackingEnabled: prevEnabled,
                    previousReminderLevel: prevReminder
                )
            )
            presentToast(
                message: nextEnabled ? "已加入跟踪（提醒默认关闭）" : "已停止跟踪",
                undoToken: token
            )
            return token
        } else {
            let matchedHolding = holdings.first {
                $0.active && IssuerRegistry.canonicalName(for: $0.institution) == offer.canonicalIssuer
            }
            let record = ParticipationRecord(
                offerId: offerId,
                periodKey: periodKey,
                subjectHoldingId: matchedHolding?.id,
                enrollmentState: offer.planningRules?.enrollmentMode == .manual ? .notEnrolled : .enrolled,
                trackingEnabled: true,
                reminderLevel: .off,
                createdAt: nextTimestamp()
            )
            participations.append(record)
            trackingOrder.removeAll { $0 == offerId }
            trackingOrder.insert(offerId, at: 0)

            let token = TargetedUndoToken(
                kind: .trackingToggle(
                    offerId: offerId,
                    periodKey: periodKey,
                    existedBefore: false,
                    previousTrackingEnabled: false,
                    previousReminderLevel: .off
                )
            )
            presentToast(
                message: "已加入跟踪（提醒默认关闭）",
                undoToken: token
            )
            return token
        }
    }

    @discardableResult
    public func confirmOpenOccurrence(identity: OccurrenceIdentity) throws -> TargetedUndoToken {
        guard let offer = offers.first(where: { $0.id == identity.offerID && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应活动。")
        }
        guard offer.planningRules?.enrollmentMode == .manual else {
            throw WorkspaceWriteError.staleState("该活动无需手动确认本期报名。")
        }
        guard let pIdx = participations.firstIndex(where: {
            $0.id == identity.participationID
                && $0.offerId == identity.offerID
                && $0.periodKey == identity.periodKey
                && $0.trackingEnabled
        }) else {
            throw WorkspaceWriteError.staleState("当前活动未处于跟踪状态，请先加入跟踪。")
        }

        guard makeOpenOccurrence(for: offer, participation: participations[pIdx])?.identity == identity else {
            throw WorkspaceWriteError.staleState("场次已变更，请刷新后核对。")
        }
        let previousOccurrenceState = participations[pIdx].occurrenceState(for: identity)
        let previousEnrollment = participations[pIdx].enrollmentState
        let effectiveStatus = previousOccurrenceState?.status ?? previousEnrollment
        guard effectiveStatus == .notEnrolled else {
            throw WorkspaceWriteError.staleState("本期报名已记录，无需重复确认。")
        }

        let now = nextTimestamp()
        participations[pIdx].setOccurrenceState(.enrolled, for: identity, now: now)

        let token = TargetedUndoToken(
            kind: .occurrenceConfirmation(
                identity: identity,
                previousOccurrenceState: previousOccurrenceState,
                previousEnrollmentState: previousEnrollment
            )
        )
        let periodLabel = offerMeta[identity.offerID]?.periodDisplay ?? identity.periodKey
        presentToast(
            message: "已记录「\(periodLabel)」报名",
            undoToken: token
        )
        return token
    }

    @discardableResult
    public func deductSharedPool(entitlementId: String, minorUnits: Int64) throws -> TargetedUndoToken {
        guard minorUnits > 0 else {
            throw WorkspaceWriteError.invalidQuantity("扣减数量必须大于 0。")
        }
        guard let idx = entitlements.firstIndex(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应共享权益。")
        }
        guard entitlements[idx].family == .allowancePool else {
            throw WorkspaceWriteError.invalidQuantity("仅共享额度支持按数量扣减。")
        }
        guard let currentBalance = BalanceCalculator.remainingBalance(from: entitlements[idx].logs) else {
            throw WorkspaceWriteError.invalidQuantity("当前共享池缺少有效余额记录。")
        }
        guard minorUnits <= currentBalance.minorUnits else {
            throw WorkspaceWriteError.invalidQuantity("扣减数量不能大于当前剩余余额。")
        }

        let previousState = entitlements[idx].state
        let now = nextTimestamp()
        let entry = EntitlementLogEntry(
            id: UUID().uuidString,
            kind: .use,
            deltaMinorUnits: -minorUnits,
            unit: currentBalance.unit,
            effectiveAt: now,
            origin: capabilities.isMac ? .manualMac : .manualIphone,
            createdAt: now
        )

        var updatedLogs = entitlements[idx].logs
        updatedLogs.append(entry)
        entitlements[idx].logs = updatedLogs

        let nextBalance = BalanceCalculator.remainingBalance(from: updatedLogs)
        if let nextBalance, nextBalance.minorUnits <= 0 {
            entitlements[idx].state = .used
        }

        let token = TargetedUndoToken(
            kind: .sharedPoolDeduction(
                entitlementId: entitlementId,
                logEntryId: entry.id,
                previousState: previousState
            )
        )
        let remainderText = nextBalance?.formattedString ?? "0"
        presentToast(
            message: "共享池已扣减，剩余 \(remainderText)",
            undoToken: token
        )
        return token
    }

    @discardableResult
    public func markVoucherUsed(entitlementId: String) throws -> TargetedUndoToken {
        guard let idx = entitlements.firstIndex(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            throw WorkspaceWriteError.recordNotFound("未找到对应优惠券。")
        }
        guard entitlements[idx].family == .voucherInstance else {
            throw WorkspaceWriteError.invalidQuantity("仅单张优惠券支持直接标记已使用。")
        }
        let previousState = entitlements[idx].state
        guard previousState == .available else {
            throw WorkspaceWriteError.staleState("该优惠券已不在可用状态。")
        }

        entitlements[idx].state = .used
        let token = TargetedUndoToken(
            kind: .voucherMarkUsed(entitlementId: entitlementId, previousState: previousState)
        )
        presentToast(
            message: "已标记「\(entitlements[idx].title)」为已使用",
            undoToken: token
        )
        return token
    }

    @discardableResult
    public func confirmReceipt(
        receiptId: String,
        choice: ReceiptConfirmationChoice
    ) throws -> TargetedUndoToken {
        guard capabilities.canConfirmReceipts else {
            throw WorkspaceWriteError.unsupportedOnDevice("待核对回执仅支持在 Mac 上确认。")
        }
        guard let qIdx = pendingReceiptQueue.firstIndex(where: { $0.id == receiptId }) else {
            throw WorkspaceWriteError.staleState("这条回执已处理。")
        }
        let receipt = pendingReceiptQueue[qIdx]

        let appliedEffect: ReceiptAppliedEffect
        let toastMessage: String

        switch choice {
        case .ignore:
            appliedEffect = .ignored
            toastMessage = "已忽略该回执"

        case .bindOffer(let offerId):
            guard case .enrollmentCandidates(let candidates) = receipt.targetKind,
                  candidates.contains(offerId),
                  let offer = offers.first(where: { $0.id == offerId && $0.deletedAt == nil }) else {
                throw WorkspaceWriteError.recordNotFound("所选活动不可用。")
            }
            let periodKey = receipt.pendingFact.fact.period ?? offerMeta[offerId]?.periodKey ?? "2026-12"

            if let pIdx = participations.firstIndex(where: { $0.offerId == offerId && $0.periodKey == periodKey }) {
                let prevEnrollment = participations[pIdx].enrollmentState
                let prevTracking = participations[pIdx].trackingEnabled
                // Binding a receipt to a stopped campaign records enrollment without silently re-tracking.
                participations[pIdx].enrollmentState = .enrolled
                appliedEffect = .boundOffer(
                    offerId: offerId,
                    periodKey: periodKey,
                    createdParticipation: false,
                    previousEnrollmentState: prevEnrollment,
                    previousTrackingEnabled: prevTracking
                )
            } else {
                let matchedHolding = holdings.first {
                    $0.active && IssuerRegistry.canonicalName(for: $0.institution) == offer.canonicalIssuer
                }
                let record = ParticipationRecord(
                    offerId: offerId,
                    periodKey: periodKey,
                    subjectHoldingId: matchedHolding?.id,
                    enrollmentState: .enrolled,
                    trackingEnabled: true,
                    reminderLevel: .off,
                    sourceIds: [receiptId],
                    createdAt: nextTimestamp()
                )
                participations.append(record)
                trackingOrder.removeAll { $0 == offerId }
                trackingOrder.insert(offerId, at: 0)
                appliedEffect = .boundOffer(
                    offerId: offerId,
                    periodKey: periodKey,
                    createdParticipation: true,
                    previousEnrollmentState: nil,
                    previousTrackingEnabled: nil
                )
            }
            toastMessage = "已将回执归属到「\(offer.title)」"

        case .applySharedPoolUsage(let entitlementId, let minorUnits):
            guard case .sharedPoolUsage(let expectedEntitlementId, _, let unit) = receipt.targetKind,
                  expectedEntitlementId == entitlementId,
                  minorUnits > 0 else {
                throw WorkspaceWriteError.invalidQuantity("回执核销目标不匹配。")
            }
            guard let eIdx = entitlements.firstIndex(where: { $0.id == entitlementId && $0.deletedAt == nil }),
                  let currentBalance = BalanceCalculator.remainingBalance(from: entitlements[eIdx].logs) else {
                throw WorkspaceWriteError.recordNotFound("未找到对应的共享额度。")
            }
            guard minorUnits <= currentBalance.minorUnits else {
                throw WorkspaceWriteError.invalidQuantity("核销点数超过当前共享池余额。")
            }

            let previousState = entitlements[eIdx].state
            let now = nextTimestamp()
            let entry = EntitlementLogEntry(
                id: UUID().uuidString,
                kind: .use,
                deltaMinorUnits: -minorUnits,
                unit: unit,
                effectiveAt: now,
                origin: .official,
                sourceId: receiptId,
                createdAt: now
            )
            var logs = entitlements[eIdx].logs
            logs.append(entry)
            entitlements[eIdx].logs = logs

            let nextBalance = BalanceCalculator.remainingBalance(from: logs)
            if let nextBalance, nextBalance.minorUnits <= 0 {
                entitlements[eIdx].state = .used
            }
            appliedEffect = .appliedSharedPoolUsage(
                entitlementId: entitlementId,
                logEntryId: entry.id,
                previousState: previousState
            )
            let remainderText = nextBalance?.formattedString ?? "0"
            toastMessage = "已确认共享池核销，剩余 \(remainderText)"
        }

        pendingReceiptQueue.remove(at: qIdx)
        resolvedReceiptsById[receiptId] = (receipt: receipt, originalIndex: qIdx)

        let token = TargetedUndoToken(
            kind: .receiptConfirmation(receiptId: receiptId, appliedEffect: appliedEffect)
        )
        presentToast(message: toastMessage, undoToken: token)
        return token
    }

    @discardableResult
    public func performUndo(_ token: TargetedUndoToken) -> Bool {
        guard !consumedUndoIds.contains(token.id) else { return false }

        let reverted: Bool
        switch token.kind {
        case .favoriteToggle(let offerId, let previousValue):
            guard let idx = offers.firstIndex(where: { $0.id == offerId && $0.deletedAt == nil }) else {
                return false
            }
            offers[idx].isFavorite = previousValue
            reverted = true

        case .trackingToggle(
            let offerId,
            let periodKey,
            let existedBefore,
            let previousTrackingEnabled,
            let previousReminderLevel
        ):
            if existedBefore {
                guard let pIdx = participations.firstIndex(where: {
                    $0.offerId == offerId && $0.periodKey == periodKey
                }) else {
                    return false
                }
                participations[pIdx].trackingEnabled = previousTrackingEnabled
                participations[pIdx].reminderLevel = previousReminderLevel
            } else {
                // Guard: if the user already confirmed enrollment on this newly tracked offer,
                // keep the confirmed tracking entry rather than silently dropping it.
                if let pIdx = participations.firstIndex(where: {
                    $0.offerId == offerId && $0.periodKey == periodKey
                }) {
                    if participations[pIdx].enrollmentState == .enrolled &&
                        offers.first(where: { $0.id == offerId })?.planningRules?.enrollmentMode == .manual {
                        presentToast(message: "已有已确认报名记录，保留当前跟踪", undoToken: nil)
                        return false
                    }
                    participations.remove(at: pIdx)
                }
                trackingOrder.removeAll { $0 == offerId }
            }
            reverted = true

        case .occurrenceConfirmation(let identity, let previousOccurrenceState, let previousEnrollmentState):
            guard let pIdx = participations.firstIndex(where: {
                $0.id == identity.participationID && $0.offerId == identity.offerID && $0.periodKey == identity.periodKey
            }) else {
                return false
            }
            guard participations[pIdx].enrollmentState == previousEnrollmentState else { return false }
            var states = participations[pIdx].occurrenceStates
            if let previousOccurrenceState {
                states[identity.stateKey] = previousOccurrenceState
            } else {
                states.removeValue(forKey: identity.stateKey)
            }
            participations[pIdx].occurrenceStates = states
            reverted = true

        case .sharedPoolDeduction(let entitlementId, let logEntryId, let previousState):
            reverted = softDeleteLogEntry(
                entitlementId: entitlementId,
                logEntryId: logEntryId,
                fallbackState: previousState
            )

        case .voucherMarkUsed(let entitlementId, let previousState):
            guard let idx = entitlements.firstIndex(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
                return false
            }
            entitlements[idx].state = previousState
            reverted = true

        case .receiptConfirmation(let receiptId, let appliedEffect):
            guard let archived = resolvedReceiptsById.removeValue(forKey: receiptId) else {
                return false
            }
            switch appliedEffect {
            case .ignored:
                break
            case .boundOffer(
                let offerId,
                let periodKey,
                let createdParticipation,
                let previousEnrollmentState,
                let previousTrackingEnabled
            ):
                if createdParticipation {
                    participations.removeAll { $0.offerId == offerId && $0.periodKey == periodKey }
                    trackingOrder.removeAll { $0 == offerId }
                } else if let pIdx = participations.firstIndex(where: {
                    $0.offerId == offerId && $0.periodKey == periodKey
                }) {
                    if let prevEnroll = previousEnrollmentState {
                        participations[pIdx].enrollmentState = prevEnroll
                    }
                    if let prevTrack = previousTrackingEnabled {
                        participations[pIdx].trackingEnabled = prevTrack
                    }
                }
            case .appliedSharedPoolUsage(let entitlementId, let logEntryId, let previousState):
                _ = softDeleteLogEntry(
                    entitlementId: entitlementId,
                    logEntryId: logEntryId,
                    fallbackState: previousState
                )
            }
            let insertAt = min(archived.originalIndex, pendingReceiptQueue.count)
            pendingReceiptQueue.insert(archived.receipt, at: insertAt)
            reverted = true
        }

        if reverted {
            consumedUndoIds.insert(token.id)
            presentToast(message: "已撤销刚才的操作", undoToken: nil)
        }
        return reverted
    }

    public func dismissToast() {
        activeToast = nil
    }

    public func resetSyntheticLibrary() {
        let fresh = SyntheticWorkspaceFixtures.makeInitialSnapshot()
        holdings = fresh.holdings
        offers = fresh.offers
        participations = fresh.participations
        entitlements = fresh.entitlements
        pendingReceiptQueue = fresh.pendingReceipts
        resolvedReceiptsById = [:]
        offerMeta = fresh.offerMeta
        priorPeriodNotes = fresh.priorPeriodNotes
        trackingOrder = fresh.trackingOrder
        consumedUndoIds = []
        activeToast = WorkspaceToast(message: "已重置为初始合成示例数据")
    }

    // MARK: - Private Helpers

    private func evaluateFit(for offer: OfferRecord) -> FitStatus {
        FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: true)
    }

    private func activeParticipation(for offerId: String) -> ParticipationRecord? {
        let preferredPeriod = offerMeta[offerId]?.periodKey
        if let preferredPeriod,
           let exact = participations.first(where: { $0.offerId == offerId && $0.periodKey == preferredPeriod }) {
            return exact
        }
        return participations.first(where: { $0.offerId == offerId })
    }

    private func makeOpenOccurrence(
        for offer: OfferRecord,
        participation: ParticipationRecord?
    ) -> OpenOccurrenceSummary? {
        guard let participation, participation.trackingEnabled else { return nil }
        guard offer.planningRules?.enrollmentMode == .manual else { return nil }
        let meta = offerMeta[offer.id]
        guard let identity = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer], participations: [participation], holdings: holdings,
            profile: .init(catalogInitialized: true), from: previewInstant,
            to: referenceDate.addingDays(31).date(in: previewZone.identifier)!,
            localTimeZone: previewZone, includeInactiveStates: true
        ).first(where: { $0.identity.kind == .enrollmentWindow })?.identity else { return nil }
        let effectiveState = participation.occurrenceState(for: identity)?.status ?? participation.enrollmentState
        return OpenOccurrenceSummary(
            identity: identity,
            periodLabel: meta?.periodDisplay ?? participation.periodKey,
            deadlineLabel: meta?.deadlineDisplay ?? offer.deadline ?? "",
            enrollmentState: effectiveState,
            isManualEnrollment: true
        )
    }

    private func classifyTrackingStatus(
        offer: OfferRecord,
        participation: ParticipationRecord,
        headline: ProgressSnapshot?,
        openOccurrence: OpenOccurrenceSummary?
    ) -> (String, TrackingStatusFilter) {
        if let openOccurrence, openOccurrence.canConfirmNow {
            return ("待报名 · \(openOccurrence.deadlineLabel)", .needsEnrollment)
        }
        if headline?.isAchieved == true {
            return ("已达标 · 待领取", .claimable)
        }
        if openOccurrence?.enrollmentState == .enrolled || participation.enrollmentState == .enrolled {
            if let headline {
                return (headline.label, .inProgress)
            }
            return ("已报名 · 进行中", .inProgress)
        }
        return ("跟踪中", .inProgress)
    }

    private func makeWalletRow(
        for item: EntitlementRecord,
        contextHoldingId: String?
    ) -> WalletEntitlementRow {
        let balance = BalanceCalculator.remainingBalance(from: item.logs)
        let displayValue: String
        if let balance {
            displayValue = balance.formattedString
        } else {
            displayValue = item.valueDisplay
        }

        let latestLog = item.logs
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt > rhs.effectiveAt }
                return lhs.createdAt > rhs.createdAt
            }
            .first

        let latestChangeText: String?
        if let latestLog {
            let qty = ScaledQuantity(minorUnits: abs(latestLog.deltaMinorUnits), unit: latestLog.unit).formattedString
            let prefix: String
            switch latestLog.kind {
            case .use: prefix = "最近扣减 −\(qty)"
            case .grant: prefix = "最近发放 +\(qty)"
            case .balanceCheckpoint: prefix = "官方余额 \(qty)"
            case .calibration: prefix = "手动校准 \(qty)"
            }
            latestChangeText = prefix
        } else {
            latestChangeText = nil
        }

        let expiryDisplay: String?
        if let exp = item.expiresAt, let civil = CivilDate(isoString: exp) {
            expiryDisplay = "\(civil.month)/\(civil.day) 到期"
        } else {
            expiryDisplay = nil
        }

        return WalletEntitlementRow(
            entitlement: item,
            contextHoldingId: contextHoldingId,
            balance: balance,
            displayValue: displayValue,
            sharedCardCount: item.linkedHoldingIds.count,
            latestChangeText: latestChangeText,
            expiryDisplay: expiryDisplay
        )
    }

    private func softDeleteLogEntry(
        entitlementId: String,
        logEntryId: String,
        fallbackState: EntitlementState
    ) -> Bool {
        guard let idx = entitlements.firstIndex(where: { $0.id == entitlementId && $0.deletedAt == nil }) else {
            return false
        }
        var logs = entitlements[idx].logs
        guard let logIdx = logs.firstIndex(where: { $0.id == logEntryId && $0.deletedAt == nil }) else {
            return false
        }
        logs[logIdx].deletedAt = nextTimestamp()
        entitlements[idx].logs = logs

        if let bal = BalanceCalculator.remainingBalance(from: logs) {
            entitlements[idx].state = bal.minorUnits > 0 ? .available : .used
        } else {
            entitlements[idx].state = fallbackState
        }
        return true
    }

    private func expandedSearchTokens(from query: String) -> [[String]] {
        guard !query.isEmpty else { return [] }
        return query
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map { raw in
                let token = String(raw)
                var alternatives = [token]
                let aliasHits = IssuerRegistry.aliases(for: token).map { $0.lowercased() }
                alternatives.append(contentsOf: aliasHits)
                return Array(Set(alternatives))
            }
    }

    private func nextTimestamp() -> String {
        mutationSequence += 1
        // Strictly monotonic synthetic timestamps on the fixed preview day (2026-12-18).
        let seconds = 10 + mutationSequence
        let min = 45 + (seconds / 60)
        let sec = seconds % 60
        return String(format: "2026-12-18T02:%02d:%02dZ", min % 60, sec)
    }

    private func presentToast(message: String, undoToken: TargetedUndoToken?) {
        activeToast = WorkspaceToast(message: message, undoToken: undoToken)
    }
}
