import DealRadarCore
import Foundation

// MARK: - Navigation & Device Capabilities

/// Primary product spaces in the Mac sidebar.
public enum PrimarySpace: String, CaseIterable, Identifiable, Hashable, Sendable {
    case discovery
    case cardApply
    case tracking
    case wallet
    case benefits

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .discovery: return "发现"
        case .cardApply: return "开卡礼"
        case .tracking: return "跟踪"
        case .wallet: return "卡包"
        case .benefits: return "权益券"
        }
    }

    public var institutionTabTitle: String {
        switch self {
        case .discovery: return "活动"
        case .cardApply: return "开卡礼"
        case .tracking: return "跟踪"
        case .wallet: return "卡片"
        case .benefits: return "权益券"
        }
    }

    public var systemImage: String {
        switch self {
        case .discovery: return "safari"
        case .cardApply: return "gift"
        case .tracking: return "checklist"
        case .wallet: return "creditcard"
        case .benefits: return "ticket"
        }
    }
}

public typealias WorkspaceSpace = PrimarySpace

/// Two peer scopes inside Discovery.
public enum DiscoveryScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case discovery
    case favorites

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .discovery: return "发现"
        case .favorites: return "收藏"
        }
    }
}

/// Sort order for the Discovery list.
public enum DiscoverySortOrder: String, CaseIterable, Identifiable, Hashable, Sendable {
    case byTime
    case byInstitution

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .byTime: return "按时间"
        case .byInstitution: return "按机构"
        }
    }
}

/// Legacy single-select status filter in Tracking (retained for contract compatibility).
public enum TrackingStatusFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case needsEnrollment
    case inProgress
    case claimable

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .needsEnrollment: return "待报名"
        case .inProgress: return "进行中"
        case .claimable: return "待领取"
        }
    }
}

/// Multi-select phase filters in Tracking space (M7).
public enum TrackingPhaseFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case needsEnrollment
    case inProgress
    case claimable
    case promised
    case history

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsEnrollment: return "待报名"
        case .inProgress: return "进行中"
        case .claimable: return "待领取"
        case .promised: return "待发放"
        case .history: return "历史"
        }
    }
}

/// Display mode for Tracking space (`列表` / `日历`).
public enum TrackingDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case list
    case calendar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .list: return "列表"
        case .calendar: return "日历"
        }
    }
}

/// Display mode for Wallet (`我的卡片` / `航司会籍` / `出行速查`).
public enum WalletDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case byCard
    case airlines
    case travelLookup

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .byCard: return "我的卡片"
        case .airlines: return "航司会籍"
        case .travelLookup: return "出行速查"
        }
    }
}

/// Display mode for Benefits space (`按状态` / `按到期`).
public enum BenefitsDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case byStatus
    case byExpiry

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .byStatus: return "按状态"
        case .byExpiry: return "按到期"
        }
    }
}

/// Eight-state status filter in Unified Wallet (M6).
public enum WalletStatusFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case current
    case available
    case claimable
    case promised
    case used
    case expired
    case fulfilled
    case credited

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .current: return "当前"
        case .available: return "可用"
        case .claimable: return "待领取"
        case .promised: return "待发放"
        case .used: return "已使用"
        case .expired: return "已过期"
        case .fulfilled: return "已兑现"
        case .credited: return "已入账"
        }
    }

    public func matches(_ state: EntitlementState) -> Bool {
        switch self {
        case .current:
            return state == .available || state == .claimable || state == .promised
        case .available: return state == .available
        case .claimable: return state == .claimable
        case .promised: return state == .promised
        case .used: return state == .used
        case .expired: return state == .expired
        case .fulfilled: return state == .fulfilled
        case .credited: return state == .credited
        }
    }
}

/// Split-pane macOS Settings tabs.
public enum SettingsTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case operations
    case consumed
    case sources
    case notifications
    case walletExport
    case hiddenTrash

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .operations: return "运行与状态"
        case .consumed: return "已消费信息"
        case .sources: return "数据源与模型"
        case .notifications: return "提醒与勿扰"
        case .walletExport: return "卡包与导出"
        case .hiddenTrash: return "隐藏与回收站"
        }
    }

    public var systemImage: String {
        switch self {
        case .operations: return "waveform.path.ecg"
        case .consumed: return "bubble.left"
        case .sources: return "cpu"
        case .notifications: return "bell"
        case .walletExport: return "wallet.bifold"
        case .hiddenTrash: return "trash"
        }
    }
}

/// Operations health summary for the sidebar status bar.
public enum OperationsHealthStatus: Equatable, Hashable, Sendable {
    case healthy
    case paused
    case warning(failedCount: Int)

    public var label: String {
        switch self {
        case .healthy: return "本地识别正常"
        case .paused: return "识别已暂停"
        case .warning(let count): return "\(count) 条待处理异常"
        }
    }
}

/// Back-navigation snapshot capturing the previous workspace location.
public struct NavigationSnapshot: Hashable, Sendable {
    public let space: PrimarySpace
    public let institutionKey: String?
    public let institutionSpace: PrimarySpace
    public let discoveryScope: DiscoveryScope
    public let walletDisplayMode: WalletDisplayMode
    public let selectedOfferId: String?
    public let selectedTrackedOfferId: String?
    let trackingPeriodKey: String?
    let trackingOccurrence: OccurrenceIdentity?
    public let selectedWalletRowId: String?
    public let selectedAirlineEntitlementId: String?
    public let selectedBenefitRowId: String?
    public let globalSearchQuery: String?
    public let title: String

    public init(
        space: PrimarySpace,
        institutionKey: String?,
        institutionSpace: PrimarySpace,
        discoveryScope: DiscoveryScope,
        walletDisplayMode: WalletDisplayMode = .byCard,
        selectedOfferId: String?,
        selectedTrackedOfferId: String?,
        selectedWalletRowId: String?,
        selectedAirlineEntitlementId: String? = nil,
        selectedBenefitRowId: String? = nil,
        trackingPeriodKey: String? = nil,
        trackingOccurrence: OccurrenceIdentity? = nil,
        globalSearchQuery: String?,
        title: String
    ) {
        self.space = space
        self.institutionKey = institutionKey
        self.institutionSpace = institutionSpace
        self.discoveryScope = discoveryScope
        self.walletDisplayMode = walletDisplayMode
        self.selectedOfferId = selectedOfferId
        self.selectedTrackedOfferId = selectedTrackedOfferId
        self.trackingPeriodKey = trackingPeriodKey
        self.trackingOccurrence = trackingOccurrence
        self.selectedWalletRowId = selectedWalletRowId
        self.selectedAirlineEntitlementId = selectedAirlineEntitlementId
        self.selectedBenefitRowId = selectedBenefitRowId
        self.globalSearchQuery = globalSearchQuery
        self.title = title
    }
}

// MARK: - AI Recognition Pipeline Intake Models

public enum AIRecognitionSampleKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case text
    case poster
    case card

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: return "活动文案"
        case .poster: return "活动海报"
        case .card: return "银行卡截图"
        }
    }
}

public enum AIRecognitionResultKind: String, Hashable, Sendable {
    case offer
    case card
}

public enum AIRecognitionDedupStatus: Hashable, Sendable {
    case new
    case merge(existingOfferId: String, title: String)
    case inTrash(offerId: String)
    case dismissed(offerId: String)
    case existingCard(holdingId: String, name: String)
}

public struct AIRecognitionResult: Hashable, Sendable {
    public var steps: [String]
    public var kind: AIRecognitionResultKind
    public var dedupStatus: AIRecognitionDedupStatus
    public var issuerKey: String
    public var title: String
    public var benefit: String
    public var category: OfferCategory
    public var deadline: String
    public var conditionSummary: String
    public var cardName: String
    public var cardNetwork: CardNetwork
    public var cardType: CardType
    public var cardTier: CardTier
    public var cardLast4: String
    public var note: String
    public var rawText: String

    public init(
        steps: [String],
        kind: AIRecognitionResultKind,
        dedupStatus: AIRecognitionDedupStatus,
        issuerKey: String,
        title: String = "",
        benefit: String = "",
        category: OfferCategory = .directDiscount,
        deadline: String = "2026-12-31",
        conditionSummary: String = "",
        cardName: String = "",
        cardNetwork: CardNetwork = .unionpay,
        cardType: CardType = .credit,
        cardTier: CardTier = .platinum,
        cardLast4: String = "",
        note: String = "",
        rawText: String = ""
    ) {
        self.steps = steps
        self.kind = kind
        self.dedupStatus = dedupStatus
        self.issuerKey = issuerKey
        self.title = title
        self.benefit = benefit
        self.category = category
        self.deadline = deadline
        self.conditionSummary = conditionSummary
        self.cardName = cardName
        self.cardNetwork = cardNetwork
        self.cardType = cardType
        self.cardTier = cardTier
        self.cardLast4 = cardLast4
        self.note = note
        self.rawText = rawText
    }
}

public struct AIRecognitionDraft: Hashable, Sendable {
    public var text: String
    public var imageData: Data?
    public var imageName: String?
    public var sampleKind: AIRecognitionSampleKind?
    public var result: AIRecognitionResult?

    public init(
        text: String = "",
        imageData: Data? = nil,
        imageName: String? = nil,
        sampleKind: AIRecognitionSampleKind? = nil,
        result: AIRecognitionResult? = nil
    ) {
        self.text = text
        self.imageData = imageData
        self.imageName = imageName
        self.sampleKind = sampleKind
        self.result = result
    }

    public var hasInput: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || imageData != nil || imageName != nil
    }
}

// MARK: - Targeted Undo & Transient Feedback

/// Field- and entry-scoped undo descriptor. Reverting an action must only undo
/// the specific record field or log entry ID without clobbering unrelated changes.
public enum TargetedUndoKind: Hashable, Sendable {
    case favoriteToggle(offerId: String, previousValue: Bool)
    case trackingToggle(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String?,
        existedBefore: Bool,
        previousTrackingEnabled: Bool,
        previousReminderLevel: ReminderLevel
    )
    case occurrenceConfirmation(
        identity: OccurrenceIdentity,
        previousEnrollmentState: EnrollmentState
    )
    case entitlementUse(
        entitlementId: String,
        logEntryId: String
    )
    case receiptConfirmation(ReceiptAppliedEffect)
    case offerDismissal(offerId: String, previousDismissed: Bool)
    case seriesIgnore(seriesKey: String)
    case offerSoftDelete(offerId: String, undo: OfferDeletionUndo)
    case entitlementSoftDelete(entitlementId: String)
    case aiCommitOffer(offerId: String, wasNew: Bool)
    case aiCommitHolding(holdingId: String)
    case sourceErrorFlag(
        sourceId: String,
        hadFlag: Bool,
        previousCategory: SourceErrorCategory?,
        previousNote: String?
    )
    case manualProgress(
        participationId: String,
        snapshotId: String,
        clearedAchievementIds: [String] = []
    )
}

/// Captures the exact minimal state delta produced by confirming or ignoring a receipt.
public enum ReceiptAppliedEffect: Hashable, Sendable {
    case ignoredCampaignFact(CampaignDismissalUndo)
    case boundOffer(EnrollmentReceiptUndo)
    case appliedSharedPoolUsage(handle: ReceiptUndoHandle)
}

public struct TargetedUndoToken: Identifiable, Hashable, Sendable {
    public let id: String
    public let kind: TargetedUndoKind

    public init(id: String = UUID().uuidString, kind: TargetedUndoKind) {
        self.id = id
        self.kind = kind
    }
}

public enum WorkspaceToastSecondaryAction: Hashable, Sendable {
    case openReminder(offerId: String)

    public var label: String {
        switch self {
        case .openReminder: return "设置提醒"
        }
    }
}

public struct WorkspaceToast: Identifiable, Hashable, Sendable {
    public let id: String
    public let message: String
    public let undoToken: TargetedUndoToken?
    public let openURL: URL?
    public let openURLLabel: String
    public let secondaryAction: WorkspaceToastSecondaryAction?

    public init(
        id: String = UUID().uuidString,
        message: String,
        undoToken: TargetedUndoToken? = nil,
        openURL: URL? = nil,
        openURLLabel: String = "浏览器打开",
        secondaryAction: WorkspaceToastSecondaryAction? = nil
    ) {
        self.id = id
        self.message = message
        self.undoToken = undoToken
        self.openURL = openURL
        self.openURLLabel = openURLLabel
        self.secondaryAction = secondaryAction
    }
}

// MARK: - Errors & Receipt Actions

public enum WorkspaceWriteError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedOnDevice(String)
    case recordNotFound(String)
    case invalidQuantity(String)
    case staleState(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOnDevice(let msg),
             .recordNotFound(let msg),
             .invalidQuantity(let msg),
             .staleState(let msg):
            return msg
        }
    }
}

public enum ReceiptTargetKind: Hashable, Sendable {
    case campaignCandidates(offerIds: [String])
    case sharedPoolUsage(quantity: ScaledQuantity)
    case sharedPoolBalanceCheckpoint(balance: ScaledQuantity)
}

/// Mac-only pending receipt projection backed by `DealRadarCore.PendingFactItem`.
public struct SyntheticPendingReceipt: Identifiable, Hashable, Sendable {
    public let id: String
    public let pendingFact: PendingFactItem
    public let headline: String
    public let rawExcerpt: String
    public let receivedDisplay: String
    public let targetKind: ReceiptTargetKind

    public init(
        pendingFact: PendingFactItem,
        headline: String,
        rawExcerpt: String,
        receivedDisplay: String,
        targetKind: ReceiptTargetKind
    ) {
        self.id = pendingFact.id
        self.pendingFact = pendingFact
        self.headline = headline
        self.rawExcerpt = rawExcerpt
        self.receivedDisplay = receivedDisplay
        self.targetKind = targetKind
    }
}

public enum ReceiptConfirmationChoice: Hashable, Sendable {
    case bindOffer(offerId: String, period: String? = nil, holdingID: String? = nil, slot: String? = nil, verifiedCycle: EnrollmentCycle? = nil)
    case matchVoucher(entitlementId: String)
    case applySharedPoolUsage(entitlementId: String)
    case ignore
}

// MARK: - Read Projections

public struct InstitutionSidebarItem: Identifiable, Hashable, Sendable {
    public let key: String
    public let name: String
    public let domain: IssuerDomain
    public let offerCount: Int

    public var id: String { key }
}

public struct InstitutionSidebarGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let items: [InstitutionSidebarItem]
}

public struct OpenOccurrenceSummary: Hashable, Sendable {
    public let identity: OccurrenceIdentity
    public let periodLabel: String
    public let deadlineLabel: String
    public let enrollmentState: EnrollmentState
    public let isManualEnrollment: Bool

    public var stableID: String { identity.stableID }
    public var periodKey: String { identity.periodKey }
    public var kind: OccurrenceKind { identity.kind }
    public var slotKey: String { identity.slotKey }

    public var canConfirmNow: Bool {
        isManualEnrollment && enrollmentState == .notEnrolled
    }
}

/// A stored enrollment window or timed drop, with its current action availability.
struct TrackingSlotDetail: Identifiable {
    let occurrence: TrackedOccurrence
    let state: State
    let canSkip: Bool
    let canRestore: Bool

    var id: OccurrenceIdentity { occurrence.identity }

    enum State {
        case pending, upcoming, needsVerification, enrolled, skipped, expired, stopped, ineligible, quotaReached
    }
}

public struct OfferSummary: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let fitStatus: FitStatus
    public let conditionSummary: String
    public let deadlineDisplay: String
    public let isTracked: Bool
    public let openOccurrence: OpenOccurrenceSummary?

    public var id: String { offer.id }
}

public struct OfferRuleFact: Identifiable, Hashable, Sendable {
    public let index: Int
    public let label: String
    public let value: String

    public var id: Int { index }

    public init(index: Int, label: String, value: String) {
        self.index = index
        self.label = label
        self.value = value
    }
}

public struct DiscoveryOfferGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let items: [OfferSummary]

    public init(id: String, title: String, items: [OfferSummary]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

public struct WalletExpiryBucket: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let rows: [WalletExpiryRow]

    public init(id: String, title: String, rows: [WalletExpiryRow]) {
        self.id = id
        self.title = title
        self.rows = rows
    }
}

public enum DiscoveryFitMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case defaultRelevant
    case eligibleOnly
    case pendingOnly
    case ineligibleOnly
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .defaultRelevant: return "默认 · 适用与待定"
        case .eligibleOnly: return "适用"
        case .pendingOnly: return "待定"
        case .ineligibleOnly: return "查看不适用"
        case .all: return "所有资格"
        }
    }
}

public struct OfferDetailProjection: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let fitStatus: FitStatus
    public let automaticFitStatus: FitStatus
    public let isManualFitOverride: Bool
    public let matchedHoldingsSummary: String
    public let eligibilityExplanation: String
    public let conditionSummary: String
    public let deadlineDisplay: String
    public let periodDisplay: String
    public let isTracked: Bool
    public let reminderLevel: ReminderLevel
    public let openOccurrence: OpenOccurrenceSummary?
    public let officialEvidence: [OfferEvidence]
    public let communityEvidence: [OfferEvidence]
    public let personalReminders: [PersonalReminderTime]
    public let ruleFacts: [OfferRuleFact]

    public var id: String { offer.id }
    public var changeHistory: [OfferFieldChange] { offer.changeHistory }
    public var lockedFieldKeys: Set<String> { Set(offer.userFieldTimestamps.keys) }
    public var userNotes: String? { offer.userNotes }
    public var effectiveSeriesKey: String { offer.effectiveSeriesKey }

    public init(
        offer: OfferRecord,
        fitStatus: FitStatus,
        automaticFitStatus: FitStatus? = nil,
        isManualFitOverride: Bool = false,
        matchedHoldingsSummary: String,
        eligibilityExplanation: String,
        conditionSummary: String,
        deadlineDisplay: String,
        periodDisplay: String,
        isTracked: Bool,
        reminderLevel: ReminderLevel,
        openOccurrence: OpenOccurrenceSummary?,
        officialEvidence: [OfferEvidence],
        communityEvidence: [OfferEvidence],
        personalReminders: [PersonalReminderTime] = [],
        ruleFacts: [OfferRuleFact] = []
    ) {
        self.offer = offer
        self.fitStatus = fitStatus
        self.automaticFitStatus = automaticFitStatus ?? fitStatus
        self.isManualFitOverride = isManualFitOverride
        self.matchedHoldingsSummary = matchedHoldingsSummary
        self.eligibilityExplanation = eligibilityExplanation
        self.conditionSummary = conditionSummary
        self.deadlineDisplay = deadlineDisplay
        self.periodDisplay = periodDisplay
        self.isTracked = isTracked
        self.reminderLevel = reminderLevel
        self.openOccurrence = openOccurrence
        self.officialEvidence = officialEvidence
        self.communityEvidence = communityEvidence
        self.personalReminders = personalReminders
        self.ruleFacts = ruleFacts
    }
}

public struct PriorPeriodInlineNote: Hashable, Sendable {
    public let periodKey: String
    public let label: String
    public let statusText: String
    public let valueDisplay: String?
    public let estimatedPayoutText: String?
    public let isClaimable: Bool

    public init(
        periodKey: String,
        label: String,
        statusText: String,
        valueDisplay: String? = nil,
        estimatedPayoutText: String? = nil,
        isClaimable: Bool = false
    ) {
        self.periodKey = periodKey
        self.label = label
        self.statusText = statusText
        self.valueDisplay = valueDisplay
        self.estimatedPayoutText = estimatedPayoutText
        self.isClaimable = isClaimable
    }
}

extension OfferPlanningRules {
    var usesMonthlySpendLabels: Bool {
        resetsSpendMonthly ?? ((enrollmentCycle ?? .monthly) == .monthly)
    }
}

public struct TrackedCampaignRow: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let currentParticipation: ParticipationRecord
    public let periodLabel: String
    public let statusText: String
    public let statusCategory: TrackingStatusFilter
    public let phases: Set<TrackingPhaseFilter>
    public let headlineProgress: ProgressSnapshot?
    public let includesAutoSpendEstimate: Bool
    public let priorPeriodNote: PriorPeriodInlineNote?
    public let openOccurrence: OpenOccurrenceSummary?
    public let isStopped: Bool
    public let fitStatus: FitStatus?
    public let nextDropSummary: String?

    public var isHistoryOnly: Bool { phases == [.history] && priorPeriodNote == nil }

    public var isSpendAchieved: Bool {
        if headlineProgress?.isAchieved == true { return true }
        let tiers = offer.planningRules?.tiers ?? []
        if let target = tiers.map(\.threshold).max(by: { $0.minorUnits < $1.minorUnits }),
           target.minorUnits > 0,
           let cur = headlineProgress?.value,
           cur.unit == target.unit,
           cur.minorUnits >= target.minorUnits {
            return true
        }
        return false
    }

    var canSetMonthlySpendReset: Bool {
        !isStopped && currentParticipation.subjectHoldingId != nil && currentParticipation.periodKey.count == 7
            && CalendarPlanner.periodBounds(for: currentParticipation.periodKey) != nil
            && offer.planningRules?.tiers?.isEmpty == false && offer.trackingState == .explicitTracked
            && currentParticipation.trackingSource == .explicit
            && (CalendarPlanner.isLongTermDeadline(offer.deadline) || CalendarPlanner.offerValidityCutoff(for: offer) != nil)
    }

    public var id: String { offer.id }

    public init(
        offer: OfferRecord,
        currentParticipation: ParticipationRecord,
        periodLabel: String,
        statusText: String,
        statusCategory: TrackingStatusFilter,
        phases: Set<TrackingPhaseFilter>? = nil,
        headlineProgress: ProgressSnapshot?,
        includesAutoSpendEstimate: Bool = false,
        priorPeriodNote: PriorPeriodInlineNote?,
        openOccurrence: OpenOccurrenceSummary?,
        isStopped: Bool = false,
        fitStatus: FitStatus? = nil,
        nextDropSummary: String? = nil
    ) {
        self.offer = offer
        self.currentParticipation = currentParticipation
        self.periodLabel = periodLabel
        self.statusText = statusText
        self.statusCategory = statusCategory
        if let phases {
            self.phases = phases
        } else {
            switch statusCategory {
            case .needsEnrollment: self.phases = [.needsEnrollment]
            case .claimable: self.phases = [.claimable]
            case .inProgress, .all: self.phases = [.inProgress]
            }
        }
        self.headlineProgress = headlineProgress
        self.includesAutoSpendEstimate = includesAutoSpendEstimate
        self.priorPeriodNote = priorPeriodNote
        self.openOccurrence = openOccurrence
        self.isStopped = isStopped
        self.fitStatus = fitStatus
        self.nextDropSummary = nextDropSummary
    }
}

public struct WalletEntitlementRow: Identifiable, Hashable, Sendable {
    public let entitlement: EntitlementRecord
    public let contextHoldingId: String?
    public let balance: ScaledQuantity?
    public let displayValue: String
    public let sharedCardCount: Int
    public let latestChangeText: String?
    public let expiryDisplay: String?

    /// Unique across card groups so a shared pool repeated under two cards keeps distinct row identity.
    public var id: String {
        "\(contextHoldingId ?? "independent")::\(entitlement.id)"
    }
}

public struct WalletHoldingGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let holding: HoldingRecord?
    public let title: String
    public let subtitle: String
    public let rows: [WalletEntitlementRow]
}

/// Compact monthly action badge rendered on a card row in `卡包 → 我的卡片`.
public struct WalletCardTodoBadge: Hashable, Sendable {
    public enum Tone: Hashable, Sendable {
        case claim
        case enroll
        case spend
        case expiring
        case done
    }
    public let text: String
    public let tone: Tone
}

/// Current-month action summary for a held card (`本月可领` + `本月刷卡/报名任务` + `14天内即将清零`),
/// plus future-period `upcomingTasks` rendered separately under `下期计划`.
public struct WalletCardTodoSummary: Hashable, Sendable {
    public let claimableRows: [WalletEntitlementRow]
    public let monthlyTasks: [TrackedCampaignRow]
    public let upcomingTasks: [TrackedCampaignRow]
    public let needsEnrollmentTasks: [TrackedCampaignRow]
    public let needsSpendTasks: [TrackedCampaignRow]
    public let expiringSoonRows: [WalletEntitlementRow]
    public let badges: [WalletCardTodoBadge]
    public let incompleteBadges: [WalletCardTodoBadge]

    public init(
        claimableRows: [WalletEntitlementRow],
        monthlyTasks: [TrackedCampaignRow],
        upcomingTasks: [TrackedCampaignRow] = [],
        needsEnrollmentTasks: [TrackedCampaignRow] = [],
        needsSpendTasks: [TrackedCampaignRow] = [],
        expiringSoonRows: [WalletEntitlementRow],
        badges: [WalletCardTodoBadge],
        incompleteBadges: [WalletCardTodoBadge] = []
    ) {
        self.claimableRows = claimableRows
        self.monthlyTasks = monthlyTasks
        self.upcomingTasks = upcomingTasks
        self.needsEnrollmentTasks = needsEnrollmentTasks
        self.needsSpendTasks = needsSpendTasks
        self.expiringSoonRows = expiringSoonRows
        self.badges = badges
        self.incompleteBadges = incompleteBadges
    }

    public var hasTodo: Bool {
        !claimableRows.isEmpty || !monthlyTasks.isEmpty || !expiringSoonRows.isEmpty
    }

    public var hasIncompleteTask: Bool {
        !needsEnrollmentTasks.isEmpty || !needsSpendTasks.isEmpty
    }
}

/// Issuer-grouped entitlements for the dedicated `权益券` (`PrimarySpace.benefits`) list.
public struct BenefitIssuerGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let issuerKey: String?
    public let title: String
    public let subtitle: String
    public let rows: [WalletEntitlementRow]
}

/// Strictly dated row for Wallet `按到期` view, splitting verified airline validity events per `(account, date, kind)`.
public struct WalletExpiryRow: Identifiable, Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        case entitlement(EntitlementRecord)
        case airlineValidity(AirlineValidityEvent)
        case cardAnnualFee(HoldingRecord, CivilDate)
        case cardRepayment(HoldingRecord, CivilDate)
    }

    public let id: String
    public let entitlementID: String
    public let issuer: String
    public let title: String
    public let detail: String
    public let localDate: CivilDate
    public let state: EntitlementState?
    public let isMuted: Bool
    public let source: Source

    public init(
        id: String,
        entitlementID: String,
        issuer: String,
        title: String,
        detail: String,
        localDate: CivilDate,
        state: EntitlementState?,
        isMuted: Bool,
        source: Source
    ) {
        self.id = id
        self.entitlementID = entitlementID
        self.issuer = issuer
        self.title = title
        self.detail = detail
        self.localDate = localDate
        self.state = state
        self.isMuted = isMuted
        self.source = source
    }
}

public struct AirlineAccountProjection: Identifiable, Hashable, Sendable {
    public let entitlement: EntitlementRecord
    public let holding: HoldingRecord?
    public let redeemableBalance: ScaledQuantity
    public let validityEvents: [AirlineValidityEvent]

    public var id: String { entitlement.id }
}

/// Cross-linked held bank card that earns miles for a specific airline (Decision D5).
public struct AirlineEarningCardSummary: Identifiable, Hashable, Sendable {
    public let holding: HoldingRecord
    public let bankName: String
    public let cardDisplayTitle: String
    public let ruleTitle: String
    public let rateSummary: String

    public var id: String { "\(holding.id)::\(ruleTitle)" }

    public init(
        holding: HoldingRecord,
        bankName: String,
        cardDisplayTitle: String,
        ruleTitle: String,
        rateSummary: String
    ) {
        self.holding = holding
        self.bankName = bankName
        self.cardDisplayTitle = cardDisplayTitle
        self.ruleTitle = ruleTitle
        self.rateSummary = rateSummary
    }
}

public struct WalletSummaryMetrics: Hashable, Sendable {
    public let deduplicatedPoolPoints: ScaledQuantity
    public let availableVoucherCount: Int
    public let redeemableMiles: ScaledQuantity
    public let linkedCardCount: Int
}

public struct EntitlementDetailProjection: Identifiable, Hashable, Sendable {
    public let entitlement: EntitlementRecord
    public let contextHoldingId: String?
    public let linkedHoldings: [HoldingRecord]
    public let remainingBalance: ScaledQuantity?
    public let activeLogs: [EntitlementLogEntry]
    public let linkedOfferTitle: String?

    public var id: String { entitlement.id }
}

/// Reverse-lookup result item for Wallet `出行速查` (transfer or lounge).
public struct TravelLookupMatchRow: Identifiable, Hashable, Sendable {
    public enum Payload: Hashable, Sendable {
        case transfer(TravelTransferEntryRecord)
        case lounge(TravelLoungeEntryRecord)
    }

    public let id: String
    public let program: TravelProgramRecord
    public let payload: Payload
    public let balanceBadges: [String]

    public var city: String {
        switch payload {
        case .transfer(let t): return t.city
        case .lounge(let l): return l.city
        }
    }

    public var countryRegion: String {
        switch payload {
        case .transfer(let t): return t.countryRegion
        case .lounge(let l): return l.countryRegion
        }
    }

    public var stationName: String {
        switch payload {
        case .transfer(let t): return t.stationName
        case .lounge(let l): return l.stationName
        }
    }

    public var stationCode: String? {
        switch payload {
        case .transfer(let t): return t.stationCode
        case .lounge(let l): return l.stationCode
        }
    }

    public var stationKind: TravelStationKind {
        switch payload {
        case .transfer(let t): return t.stationKind
        case .lounge(let l): return l.stationKind
        }
    }
}

public struct TravelStationLookupGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let countryRegion: String
    public let city: String
    public let stationName: String
    public let stationCode: String?
    public let stationKind: TravelStationKind
    public let rows: [TravelLookupMatchRow]

    public var headerTitle: String {
        let codePart = stationCode.map { " (\($0))" } ?? ""
        if stationName.contains(city) {
            return "\(stationName)\(codePart)"
        }
        return "\(city) · \(stationName)\(codePart)"
    }
}

public struct PreviewPendingItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case trackedDeadline(offerId: String)
        case expiringEntitlement(entitlementId: String)
        case airlineValidity(AirlineEventIdentity)
        case cardAnnualFee(holdingId: String, billingDate: CivilDate)
        case cardRepayment(holdingId: String, dueDate: CivilDate)
        case macReceipt(receiptId: String)
    }

    public let eventIdentity: ActionEventIdentity
    public let kind: Kind
    public let issuer: String
    public let title: String
    public let subtitle: String
    public let dueDisplay: String
    public let isUrgent: Bool

    public var id: String { eventIdentity.stableID }

    public init(
        eventIdentity: ActionEventIdentity,
        kind: Kind,
        issuer: String = "",
        title: String,
        subtitle: String,
        dueDisplay: String,
        isUrgent: Bool = false
    ) {
        self.eventIdentity = eventIdentity
        self.kind = kind
        self.issuer = issuer
        self.title = title
        self.subtitle = subtitle
        self.dueDisplay = dueDisplay
        self.isUrgent = isUrgent
    }
}

public struct PendingProjection: Hashable, Sendable {
    /// Action badge count mirrored directly from `PendingActionPlanner.plan(...).badgeCount` (3 counted sections only).
    public let badgeCount: Int
    public let receipts: [SyntheticPendingReceipt]
    public let deadlineItems: [PreviewPendingItem]
    public let expiryItems: [PreviewPendingItem]
    /// 4th non-counted section (`进行中进度 · 不计角标`) directly from `PendingActionPlanner.plan(...).items(in: .activeProgress)`.
    public let progressItems: [PendingActionItem]

    public init(
        badgeCount: Int,
        receipts: [SyntheticPendingReceipt],
        deadlineItems: [PreviewPendingItem],
        expiryItems: [PreviewPendingItem],
        progressItems: [PendingActionItem] = []
    ) {
        self.badgeCount = badgeCount
        self.receipts = receipts
        self.deadlineItems = deadlineItems
        self.expiryItems = expiryItems
        self.progressItems = progressItems
    }

    /// Panel empty state checks displayable entries independently of badge count.
    public var isEmpty: Bool {
        receipts.isEmpty && deadlineItems.isEmpty && expiryItems.isEmpty && progressItems.isEmpty
    }
}

// MARK: - Sidebar Payment Platform Grouping & Optional Display Metadata

public enum WorkspacePaymentGrouping {
    public static let otherPaymentPlatformKey = "otherpay"
    public static let otherPaymentPlatformKeys: Set<String> = [
        "applepay", "alipayhk", "jdpay", "douyinpay", "meituanpay", "ecny",
    ]
    public static let sidebarPaymentKeys = [
        "wechatpay", "alipay", "cloudquickpass", otherPaymentPlatformKey,
    ]
}

public enum WorkspaceBankGrouping {
    public static let otherBankKey = "otherbank"
    /// Banks with fewer than this many visible Discovery offers (and no active wallet holding)
    /// fold into the single 「其他银行」 sidebar tab so long-tail regional banks don't clutter navigation.
    public static let minStandaloneOfferCount = 10
}

public struct OfferDisplayMeta: Hashable, Sendable {
    public let conditionSummary: String
    public let deadlineDisplay: String
    public let periodKey: String
    public let periodDisplay: String
    public let matchedHoldingsSummary: String
    public let eligibilityExplanation: String

    public init(
        conditionSummary: String,
        deadlineDisplay: String,
        periodKey: String,
        periodDisplay: String,
        matchedHoldingsSummary: String,
        eligibilityExplanation: String
    ) {
        self.conditionSummary = conditionSummary
        self.deadlineDisplay = deadlineDisplay
        self.periodKey = periodKey
        self.periodDisplay = periodDisplay
        self.matchedHoldingsSummary = matchedHoldingsSummary
        self.eligibilityExplanation = eligibilityExplanation
    }
}

public struct ReceiptDisplayMeta: Hashable, Sendable {
    public let headline: String
    public let receivedDisplay: String

    public init(headline: String, receivedDisplay: String) {
        self.headline = headline
        self.receivedDisplay = receivedDisplay
    }
}

public struct WorkspaceDisplayCatalog: Sendable {
    public let offerMeta: [String: OfferDisplayMeta]
    public let priorPeriodNotes: [String: PriorPeriodInlineNote]
    public let receiptMeta: [String: ReceiptDisplayMeta]

    public static let empty = WorkspaceDisplayCatalog(offerMeta: [:], priorPeriodNotes: [:], receiptMeta: [:])

    public init(
        offerMeta: [String: OfferDisplayMeta] = [:],
        priorPeriodNotes: [String: PriorPeriodInlineNote] = [:],
        receiptMeta: [String: ReceiptDisplayMeta] = [:]
    ) {
        self.offerMeta = offerMeta
        self.priorPeriodNotes = priorPeriodNotes
        self.receiptMeta = receiptMeta
    }
}

// MARK: - Stable Shared Read/Write Interface

/// Stable read/write contract consumed by the Mac SwiftUI shell.
/// Production local GRDB-backed implementations conform to this protocol without changing view wiring.
@MainActor
public protocol RewardsWorkspaceContract: AnyObject {
    var referenceDate: CivilDate { get }
    var holdings: [HoldingRecord] { get }
    var activeToast: WorkspaceToast? { get }

    func institutionGroups() -> [InstitutionSidebarGroup]
    func discoveryOffers(
        scope: DiscoveryScope,
        institutionKey: String?,
        includeIneligible: Bool,
        searchQuery: String
    ) -> [OfferSummary]
    func offerDetail(offerId: String) -> OfferDetailProjection?
    func trackedCampaigns(filter: TrackingStatusFilter) -> [TrackedCampaignRow]
    func walletCardGroups() -> [WalletHoldingGroup]
    func walletSummaryMetrics() -> WalletSummaryMetrics
    func entitlementDetail(entitlementId: String, contextHoldingId: String?) -> EntitlementDetailProjection?
    func pendingProjection() -> PendingProjection
    func pendingReceipts() -> [SyntheticPendingReceipt]

    @discardableResult
    func toggleFavorite(offerId: String) -> TargetedUndoToken?
    @discardableResult
    func toggleTracking(offerId: String) -> TargetedUndoToken?
    @discardableResult
    func confirmOpenOccurrence(identity: OccurrenceIdentity) throws -> TargetedUndoToken
    @discardableResult
    func deductSharedPool(entitlementId: String, minorUnits: Int64) throws -> TargetedUndoToken
    @discardableResult
    func markVoucherUsed(entitlementId: String) throws -> TargetedUndoToken
    func pairVoucherCode(_ code: String, basedOn voucher: EntitlementRecord) throws
    @discardableResult
    func confirmReceipt(receiptId: String, choice: ReceiptConfirmationChoice) throws -> TargetedUndoToken?
    @discardableResult
    func performUndo(_ token: TargetedUndoToken) -> Bool
    func dismissToast()
    func resetSyntheticLibrary()
}
