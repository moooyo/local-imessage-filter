import DealRadarCore
import Foundation

// MARK: - Navigation & Device Capabilities

/// The three approved primary product spaces (Discovery-first).
public enum PrimarySpace: String, CaseIterable, Identifiable, Hashable, Sendable {
    case discovery
    case tracking
    case wallet

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .discovery: return "发现"
        case .tracking: return "跟踪"
        case .wallet: return "卡包"
        }
    }

    public var systemImage: String {
        switch self {
        case .discovery: return "sparkles"
        case .tracking: return "calendar.badge.checkmark"
        case .wallet: return "creditcard"
        }
    }
}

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

/// Non-exclusive status filters in Tracking.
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

/// Device-role capability boundary enforced by the shared contract.
public struct WorkspaceDeviceCapabilities: Hashable, Sendable {
    public let isMac: Bool
    /// Only Mac resolves ambiguous personal receipts (`receipt_facts`).
    public let canConfirmReceipts: Bool

    public init(isMac: Bool, canConfirmReceipts: Bool) {
        self.isMac = isMac
        self.canConfirmReceipts = canConfirmReceipts
    }

    public static let mac = WorkspaceDeviceCapabilities(isMac: true, canConfirmReceipts: true)
    public static let iphone = WorkspaceDeviceCapabilities(isMac: false, canConfirmReceipts: false)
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

public struct WorkspaceToast: Identifiable, Hashable, Sendable {
    public let id: String
    public let message: String
    public let undoToken: TargetedUndoToken?

    public init(id: String = UUID().uuidString, message: String, undoToken: TargetedUndoToken? = nil) {
        self.id = id
        self.message = message
        self.undoToken = undoToken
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

public struct OfferSummary: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let fitStatus: FitStatus
    public let conditionSummary: String
    public let deadlineDisplay: String
    public let isTracked: Bool
    public let openOccurrence: OpenOccurrenceSummary?

    public var id: String { offer.id }
}

public struct OfferDetailProjection: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let fitStatus: FitStatus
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

    public var id: String { offer.id }
}

public struct PriorPeriodInlineNote: Hashable, Sendable {
    public let periodKey: String
    public let label: String
    public let statusText: String
}

public struct TrackedCampaignRow: Identifiable, Hashable, Sendable {
    public let offer: OfferRecord
    public let currentParticipation: ParticipationRecord
    public let periodLabel: String
    public let statusText: String
    public let statusCategory: TrackingStatusFilter
    public let headlineProgress: ProgressSnapshot?
    public let priorPeriodNote: PriorPeriodInlineNote?
    public let openOccurrence: OpenOccurrenceSummary?

    public var id: String { offer.id }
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

public struct PreviewPendingItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case trackedDeadline(offerId: String)
        case expiringEntitlement(entitlementId: String)
        case macReceipt(receiptId: String)
    }

    public let eventIdentity: ActionEventIdentity
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let dueDisplay: String

    public var id: String { eventIdentity.stableID }
}

public struct PendingProjection: Hashable, Sendable {
    /// Action badge count mirrored directly from `PendingActionPlanner.plan(...).badgeCount`.
    public let badgeCount: Int
    public let receipts: [SyntheticPendingReceipt]
    public let deadlineItems: [PreviewPendingItem]
    public let expiryItems: [PreviewPendingItem]

    public init(
        badgeCount: Int,
        receipts: [SyntheticPendingReceipt],
        deadlineItems: [PreviewPendingItem],
        expiryItems: [PreviewPendingItem]
    ) {
        self.badgeCount = badgeCount
        self.receipts = receipts
        self.deadlineItems = deadlineItems
        self.expiryItems = expiryItems
    }

    /// Panel empty state checks displayable entries independently of badge count.
    public var isEmpty: Bool {
        receipts.isEmpty && deadlineItems.isEmpty && expiryItems.isEmpty
    }
}

// MARK: - Stable Shared Read/Write Interface

/// Stable read/write contract consumed by both Mac and iPhone SwiftUI shells.
/// Real GRDB/CloudKit-backed implementations can conform to this protocol later
/// without changing view wiring.
@MainActor
public protocol RewardsWorkspaceContract: AnyObject {
    var capabilities: WorkspaceDeviceCapabilities { get }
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
