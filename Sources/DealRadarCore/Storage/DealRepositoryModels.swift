import Foundation
import GRDB

// MARK: - Post-Commit Change Stream Models

public enum ChangeOrigin: String, Sendable, Hashable {
    case localUser
    case localIngestion
    case localTransaction
    case remoteSync
    case rollover
    case maintenance
}

public enum RepositoryChange: Sendable {
    case dealsUpserted(ids: [UUID], origin: ChangeOrigin)
    case dealsSoftDeleted(ids: [UUID], origin: ChangeOrigin)
    case progressUpdated(dealID: UUID, derived: DerivedCampaignProgress, origin: ChangeOrigin)
    case outboxEnqueued(taskID: UUID)
    case outboxUpdated(taskID: UUID, state: OutboxTaskState)
    case transactionsChanged
    case walletChanged
    case scanLogsChanged
    case settingsChanged(AppSettings)
}

// MARK: - Durable Outbox Models

public enum OutboxTaskState: String, Codable, Hashable, Sendable {
    case queued
    case uploading
    case uploaded
    case failed
}

public struct OutboxTaskRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let intent: String
    public let targetCampaignID: UUID?
    public let rawText: String
    public let sourceNote: String
    public var state: OutboxTaskState
    public var retryCount: Int
    public var lastError: String?
    public let attachmentSHAs: [String]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        intent: String,
        targetCampaignID: UUID? = nil,
        rawText: String = "",
        sourceNote: String = "",
        state: OutboxTaskState = .queued,
        retryCount: Int = 0,
        lastError: String? = nil,
        attachmentSHAs: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.intent = intent
        self.targetCampaignID = targetCampaignID
        self.rawText = rawText
        self.sourceNote = sourceNote
        self.state = state
        self.retryCount = retryCount
        self.lastError = lastError
        self.attachmentSHAs = attachmentSHAs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - AI Calibration Feedback Models

public enum AIFeedbackCorrectionKind: String, Codable, Hashable, Sendable {
    case ignored = "ignored"
    case reclassified = "reclassified"
    case editedMetadata = "edited_metadata"
    case promotedFromLog = "promoted_from_log"
}

public struct AIFeedbackRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let dealID: UUID?
    public let snippet: String
    public let normalizedText: String
    public let isDeal: Bool
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind
    public let correctionKind: AIFeedbackCorrectionKind
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: UUID = UUID(),
        dealID: UUID? = nil,
        snippet: String,
        normalizedText: String? = nil,
        isDeal: Bool,
        issuerName: String,
        domain: DealDomain,
        offerKind: OfferKind,
        correctionKind: AIFeedbackCorrectionKind,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.dealID = dealID
        let compact = String(
            snippet
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(120)
        )
        self.snippet = compact
        self.normalizedText = normalizedText ?? Self.normalize(compact)
        self.isDeal = isDeal
        self.issuerName = issuerName
        self.domain = domain
        self.offerKind = offerKind
        self.correctionKind = correctionKind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - SQL-Pushed Projections

/// Compact row for list rendering on macOS DealListView & iOS Tab views.
/// Excludes `raw_text`, `ocr_text`, full progress ledgers, and `associated_sources`.
public struct DealSummaryRow: FetchableRecord, Decodable, Identifiable, Hashable, Sendable {
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }

    public let id: UUID
    public let offerKind: OfferKind
    public let domain: DealDomain
    public let issuerName: String
    public let title: String
    public let benefitSummary: String
    public let lifecycleState: String
    public let expireTime: Date?
    public let rawTimeText: String
    public let discoveredAt: Date
    public let updatedAt: Date
    public let isRead: Bool
    public let userEdited: Bool
    public let needsReview: Bool
    public let sourceKind: SourceKind
    // LEFT JOIN campaign_rules (NULL for rewards)
    public let recurrence: CampaignRecurrence?
    public let progressUnit: ProgressUnit?
    public let verifiedValue: Double?
    public let estimatedDelta: Double?
    public let currentValue: Double?
    public let targetValue: Double?
    public let activePeriodKey: String?
    // Aggregated badge count (0 when none)
    public let pendingMatchCount: Int

    public enum CodingKeys: String, CodingKey {
        case id
        case offerKind = "offer_kind"
        case domain
        case issuerName = "issuer_name"
        case title
        case benefitSummary = "benefit_summary"
        case lifecycleState = "lifecycle_state"
        case expireTime = "expire_time"
        case rawTimeText = "raw_time_text"
        case discoveredAt = "discovered_at"
        case updatedAt = "updated_at"
        case isRead = "is_read"
        case userEdited = "user_edited"
        case needsReview = "needs_review"
        case sourceKind = "source_kind"
        case recurrence
        case progressUnit = "progress_unit"
        case verifiedValue = "verified_value"
        case estimatedDelta = "estimated_delta"
        case currentValue = "current_value"
        case targetValue = "target_value"
        case activePeriodKey = "active_period_key"
        case pendingMatchCount = "pending_match_count"
    }

    public var lifecycle: DealLifecycle {
        DealLifecycle(offerKind: offerKind, rawValue: lifecycleState)
            ?? DealLifecycle.defaultLifecycle(for: offerKind)
    }

    public var isDone: Bool { lifecycle.isTerminalDone }
    public var isIgnored: Bool { lifecycle.isIgnored }
    public var isActionable: Bool { lifecycle.isActionable }

    public func isEffectivelyExpired(now: Date = Date()) -> Bool {
        guard lifecycle.isActionable else { return false }
        if let expireTime {
            return expireTime < now
        }
        if !userEdited {
            let isRecurring = offerKind == .campaign && (recurrence ?? .oneTime) != .oneTime
            let staleDays = isRecurring ? DealItem.staleUndatedRecurringAgeDays : DealItem.staleUndatedAgeDays
            return now.timeIntervalSince(discoveredAt) > staleDays * 86_400
        }
        return false
    }

    public var progressFraction: Double {
        if case .campaign(let c) = lifecycle, c == .awaitingPayout || c == .completed {
            return 1.0
        }
        let target = targetValue ?? 0
        guard target > 0 else { return 0 }
        return min(1.0, max(0.0, (currentValue ?? 0) / target))
    }

    public var progressSummaryText: String {
        let unit = progressUnit ?? .checklist
        let target = targetValue ?? 0
        if unit == .checklist || target <= 0 {
            if case .campaign(let c) = lifecycle, c == .awaitingPayout || c == .completed {
                return "已达标"
            }
            return (currentValue ?? 0) >= 1 ? "已达标" : "待完成"
        }
        return "\(unit.format(currentValue ?? 0)) / \(unit.format(target))"
    }
}

public struct SidebarIssuerCount: FetchableRecord, Decodable, Identifiable, Hashable, Sendable {
    public let domain: DealDomain
    public let issuerName: String
    public let activeCount: Int
    public let totalCount: Int

    public enum CodingKeys: String, CodingKey {
        case domain
        case issuerName = "issuer_name"
        case activeCount = "active_count"
        case totalCount = "total_count"
    }

    public var id: String { "\(domain.rawValue)::\(issuerName)" }

    public var asDynamicIssuerTab: DynamicIssuerTab {
        DynamicIssuerTab(domain: domain, name: issuerName, activeCount: activeCount, totalCount: totalCount)
    }
}

public struct SidebarBucketCounts: Equatable, Hashable, Sendable {
    public let pendingRewards: Int
    public let activeCampaigns: Int
    public let expiringSoon: Int
    public let completed: Int
    public let expired: Int
    public let allDeals: Int
    public let pendingTransactionMatches: Int

    public static let zero = SidebarBucketCounts(
        pendingRewards: 0,
        activeCampaigns: 0,
        expiringSoon: 0,
        completed: 0,
        expired: 0,
        allDeals: 0,
        pendingTransactionMatches: 0
    )

    public init(
        pendingRewards: Int,
        activeCampaigns: Int,
        expiringSoon: Int,
        completed: Int,
        expired: Int,
        allDeals: Int,
        pendingTransactionMatches: Int
    ) {
        self.pendingRewards = pendingRewards
        self.activeCampaigns = activeCampaigns
        self.expiringSoon = expiringSoon
        self.completed = completed
        self.expired = expired
        self.allDeals = allDeals
        self.pendingTransactionMatches = pendingTransactionMatches
    }
}

public struct PendingTransactionMatchProjection: Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID { match.id }
    public let match: TransactionMatchRecord
    public let transaction: TransactionEvent?

    public init(match: TransactionMatchRecord, transaction: TransactionEvent?) {
        self.match = match
        self.transaction = transaction
    }
}

public struct DealDetailProjection: Equatable, Hashable, Sendable {
    public let deal: DealItem
    public let derivedProgress: DerivedCampaignProgress?
    public let progressEvents: [CampaignProgressEvent]
    public let pendingMatches: [PendingTransactionMatchProjection]
    public let attachmentURLs: [URL]

    public init(
        deal: DealItem,
        derivedProgress: DerivedCampaignProgress?,
        progressEvents: [CampaignProgressEvent],
        pendingMatches: [PendingTransactionMatchProjection],
        attachmentURLs: [URL]
    ) {
        self.deal = deal
        self.derivedProgress = derivedProgress
        self.progressEvents = progressEvents
        self.pendingMatches = pendingMatches
        self.attachmentURLs = attachmentURLs
    }
}

public struct DealListQuery: Equatable, Hashable, Sendable {
    public var destination: SidebarDestination
    public var searchQuery: String
    public var sortOrder: DealSortOrder
    public var sourceFilter: SourceKind?
    public var offerKindFilter: OfferKind?
    public var hideCompletedInOverview: Bool

    public init(
        destination: SidebarDestination = .pendingRewards,
        searchQuery: String = "",
        sortOrder: DealSortOrder = .expiringSoon,
        sourceFilter: SourceKind? = nil,
        offerKindFilter: OfferKind? = nil,
        hideCompletedInOverview: Bool = false
    ) {
        self.destination = destination
        self.searchQuery = searchQuery
        self.sortOrder = sortOrder
        self.sourceFilter = sourceFilter
        self.offerKindFilter = offerKindFilter
        self.hideCompletedInOverview = hideCompletedInOverview
    }
}

// MARK: - Shared Derived Expiration SQL Builder

/// Generates the exact SQL predicate matching `DealItem.isEffectivelyExpired(now:)` 1:1.
/// Assumes table aliases `d` (`deals`) and `cr` (`LEFT JOIN campaign_rules cr ON cr.deal_id = d.id`).
public enum DealExpirationSQL {
    public static let actionableStatesSQL = "('available', 'pending_enrollment', 'in_progress', 'awaiting_payout')"
    public static let terminalDoneStatesSQL = "('redeemed', 'completed')"
    public static let ignoredStatesSQL = "('ignored')"

    /// Evaluates to TRUE iff deal `d` is effectively expired at `:nowEpoch`.
    public static func isEffectivelyExpiredSQL(nowExpr: String = ":now") -> String {
        let staleRewardSecs = Int(DealItem.staleUndatedAgeDays * 86_400)
        let staleRecurringSecs = Int(DealItem.staleUndatedRecurringAgeDays * 86_400)
        return """
        (
            d.lifecycle_state IN \(actionableStatesSQL)
            AND (
                (d.expire_time IS NOT NULL AND d.expire_time < \(nowExpr))
                OR (
                    d.expire_time IS NULL
                    AND d.user_edited = 0
                    AND (
                        (d.offer_kind = 'campaign' AND COALESCE(cr.recurrence, 'one_time') != 'one_time' AND d.discovered_at < (\(nowExpr) - \(staleRecurringSecs)))
                        OR (NOT (d.offer_kind = 'campaign' AND COALESCE(cr.recurrence, 'one_time') != 'one_time') AND d.discovered_at < (\(nowExpr) - \(staleRewardSecs)))
                    )
                )
            )
        )
        """
    }
}
