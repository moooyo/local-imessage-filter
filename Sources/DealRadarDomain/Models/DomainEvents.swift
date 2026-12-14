import Foundation

/// Aggregate family addressed by an immutable entry in `domain_events`.
public enum DomainAggregateType: String, Codable, CaseIterable, Hashable, Sendable {
    case deal = "deal"
    case mileageAccount = "mileage_account"
    case weChatConfig = "wechat_config"
}

/// Authority tier separating re-playable AI inference proposals from permanent user edits.
/// When replaying history with a newer AI model (`modelEpoch + 1`), `.userAuthoritative` field
/// overrides are never clobbered by `.aiInference` events.
public enum DomainEventAuthority: String, Codable, CaseIterable, Hashable, Sendable {
    case aiInference = "ai_inference"
    case userAuthoritative = "user_authoritative"
    case autoTransaction = "auto_transaction"
    case systemMaintenance = "system_maintenance"
}

/// Sparse patch capturing ONLY the fields explicitly modified by a user edit.
/// Field keys (`lockedFieldNames`) mark those exact fields as permanently user-authoritative.
public struct DealFieldPatch: Codable, Equatable, Sendable {
    public var offerKind: OfferKind?
    public var issuerName: String?
    public var domain: DealDomain?
    public var title: String?
    public var benefitSummary: String?
    public var regionScope: String?
    public var conditions: [String]?
    public var startTime: Date?
    public var clearStartTime: Bool
    public var expireTime: Date?
    public var clearExpireTime: Bool
    public var rawTimeText: String?
    public var actionEntries: [ActionEntry]?
    public var campaignTargetValue: Double?
    public var campaignProgressUnit: ProgressUnit?
    public var campaignRecurrence: CampaignRecurrence?
    public var campaignRewardDescription: String?
    public var campaignPayoutTiming: String?
    public var campaignTiers: [CampaignTier]?
    public var campaignLinkedRewardIDs: [UUID]?
    public var associatedSources: [AssociatedSource]?
    public var ruleSpec: OfferRuleSpec?
    public var enrollmentCompleted: Bool?

    public init(
        offerKind: OfferKind? = nil,
        issuerName: String? = nil,
        domain: DealDomain? = nil,
        title: String? = nil,
        benefitSummary: String? = nil,
        regionScope: String? = nil,
        conditions: [String]? = nil,
        startTime: Date? = nil,
        clearStartTime: Bool = false,
        expireTime: Date? = nil,
        clearExpireTime: Bool = false,
        rawTimeText: String? = nil,
        actionEntries: [ActionEntry]? = nil,
        campaignTargetValue: Double? = nil,
        campaignProgressUnit: ProgressUnit? = nil,
        campaignRecurrence: CampaignRecurrence? = nil,
        campaignRewardDescription: String? = nil,
        campaignPayoutTiming: String? = nil,
        campaignTiers: [CampaignTier]? = nil,
        campaignLinkedRewardIDs: [UUID]? = nil,
        associatedSources: [AssociatedSource]? = nil,
        ruleSpec: OfferRuleSpec? = nil,
        enrollmentCompleted: Bool? = nil
    ) {
        self.offerKind = offerKind
        self.issuerName = issuerName
        self.domain = domain
        self.title = title
        self.benefitSummary = benefitSummary
        self.regionScope = regionScope
        self.conditions = conditions
        self.startTime = startTime
        self.clearStartTime = clearStartTime
        self.expireTime = expireTime
        self.clearExpireTime = clearExpireTime
        self.rawTimeText = rawTimeText
        self.actionEntries = actionEntries
        self.campaignTargetValue = campaignTargetValue
        self.campaignProgressUnit = campaignProgressUnit
        self.campaignRecurrence = campaignRecurrence
        self.campaignRewardDescription = campaignRewardDescription
        self.campaignPayoutTiming = campaignPayoutTiming
        self.campaignTiers = campaignTiers
        self.campaignLinkedRewardIDs = campaignLinkedRewardIDs
        self.associatedSources = associatedSources
        self.ruleSpec = ruleSpec
        self.enrollmentCompleted = enrollmentCompleted
    }

    public var isEmpty: Bool {
        lockedFieldNames.isEmpty
    }

    /// Canonical names of fields explicitly touched by this patch.
    public var lockedFieldNames: Set<String> {
        var keys = Set<String>()
        if offerKind != nil { keys.insert("offerKind") }
        if issuerName != nil { keys.insert("issuerName") }
        if domain != nil { keys.insert("domain") }
        if title != nil { keys.insert("title") }
        if benefitSummary != nil { keys.insert("benefitSummary") }
        if regionScope != nil { keys.insert("regionScope") }
        if conditions != nil { keys.insert("conditions") }
        if startTime != nil || clearStartTime { keys.insert("startTime") }
        if expireTime != nil || clearExpireTime { keys.insert("expireTime") }
        if rawTimeText != nil { keys.insert("rawTimeText") }
        if actionEntries != nil { keys.insert("actionEntries") }
        if campaignTargetValue != nil { keys.insert("campaign.targetValue") }
        if campaignProgressUnit != nil { keys.insert("campaign.progressUnit") }
        if campaignRecurrence != nil { keys.insert("campaign.recurrence") }
        if campaignRewardDescription != nil { keys.insert("campaign.rewardDescription") }
        if campaignPayoutTiming != nil { keys.insert("campaign.payoutTiming") }
        if campaignTiers != nil { keys.insert("campaign.tiers") }
        if campaignLinkedRewardIDs != nil { keys.insert("campaign.linkedRewardDealIDs") }
        if associatedSources != nil { keys.insert("associatedSources") }
        if ruleSpec != nil { keys.insert("ruleSpec") }
        if enrollmentCompleted != nil { keys.insert("enrollmentCompleted") }
        return keys
    }
}

/// Typed immutable domain event payloads for the `deal` aggregate.
public enum DealEventPayload: Codable, Equatable, Sendable {
    /// Initial ingestion or AI model re-analysis at `modelEpoch` (1, 2, ...).
    /// Portable `deal` carries stripped local paths; attachments are addressed via `attachmentSHAs`.
    case ingested(deal: DealItem, modelEpoch: Int)

    /// Sparse field patch (user-authoritative edits lock the patched fields against AI replays).
    case fieldOverridden(patch: DealFieldPatch)

    /// Explicit offer kind conversion (`reward <-> campaign`).
    case offerKindConverted(to: OfferKind, lifecycle: DealLifecycle, changedAt: Date)

    /// Lifecycle transition (redemption, completion, ignore, or explicit restore incrementing `restoreEpoch`).
    case lifecycleTransitioned(
        lifecycle: DealLifecycle,
        explicitRestore: Bool,
        changedAt: Date,
        clearedExpiredDate: Bool,
        autoCheckpointEvent: CampaignProgressEvent?
    )

    /// Appends an immutable checkpoint or signed delta into the campaign progress ledger.
    case progressEventAppended(
        event: CampaignProgressEvent,
        targetOverride: Double?,
        resultingLifecycle: DealLifecycle
    )

    /// Soft-excludes or restores a progress event and updates derived lifecycle.
    case progressEventExclusionSet(
        eventID: UUID,
        isExcluded: Bool,
        resultingLifecycle: DealLifecycle
    )

    /// Marks the deal read/unread.
    case markedRead(isRead: Bool)

    /// Soft-deletes the deal (optionally recording a cross-device canonical winner redirect).
    case softDeleted(deletedAt: Date, mergedIntoID: UUID?)

    /// Compacted snapshot checkpoint folding all events with `hlc <= compactedThroughHLC`.
    case snapshotCompacted(
        deal: DealItem,
        lockedUserFields: Set<String>,
        compactedThroughHLC: String
    )

    public var eventTypeName: String {
        switch self {
        case .ingested: "deal.ingested"
        case .fieldOverridden: "deal.field_overridden"
        case .offerKindConverted: "deal.offer_kind_converted"
        case .lifecycleTransitioned: "deal.lifecycle_transitioned"
        case .progressEventAppended: "deal.progress_event_appended"
        case .progressEventExclusionSet: "deal.progress_event_exclusion_set"
        case .markedRead: "deal.marked_read"
        case .softDeleted: "deal.soft_deleted"
        case .snapshotCompacted: "deal.snapshot_compacted"
        }
    }
}

/// Append-only immutable domain event persisted in `domain_events` and exchanged across devices.
public struct DomainEventRecord: Identifiable, Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let id: UUID
    public let aggregateType: DomainAggregateType
    public let aggregateID: UUID
    public let hlc: String
    public let authority: DomainEventAuthority
    public let schemaVersion: Int
    public let eventType: String
    public let payloadJSON: Data
    public let attachmentSHAs: [String]
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        aggregateType: DomainAggregateType,
        aggregateID: UUID,
        hlc: String,
        authority: DomainEventAuthority,
        schemaVersion: Int = DomainEventRecord.currentSchemaVersion,
        eventType: String,
        payloadJSON: Data,
        attachmentSHAs: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.aggregateType = aggregateType
        self.aggregateID = aggregateID
        self.hlc = hlc
        self.authority = authority
        self.schemaVersion = schemaVersion
        self.eventType = eventType
        self.payloadJSON = payloadJSON
        self.attachmentSHAs = attachmentSHAs
        self.createdAt = createdAt
    }

    public static func makeDealEvent(
        id: UUID = UUID(),
        dealID: UUID,
        hlc: String,
        authority: DomainEventAuthority,
        payload: DealEventPayload,
        attachmentSHAs: [String] = [],
        createdAt: Date = Date()
    ) throws -> DomainEventRecord {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)
        return DomainEventRecord(
            id: id,
            aggregateType: .deal,
            aggregateID: dealID,
            hlc: hlc,
            authority: authority,
            schemaVersion: currentSchemaVersion,
            eventType: payload.eventTypeName,
            payloadJSON: data,
            attachmentSHAs: attachmentSHAs,
            createdAt: createdAt
        )
    }

    public func decodeDealPayload() throws -> DealEventPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DealEventPayload.self, from: payloadJSON)
    }
}

/// Parity report emitted by Stage-1 dual-write verification comparing `DealEventReducer.reduce(events)`
/// against the live normalized SQLite `deals` row.
public struct DealProjectionParityReport: Equatable, Sendable {
    public let dealID: UUID
    public let eventCount: Int
    public let mismatches: [String]

    public var isExactMatch: Bool {
        mismatches.isEmpty && eventCount > 0
    }

    public init(dealID: UUID, eventCount: Int, mismatches: [String]) {
        self.dealID = dealID
        self.eventCount = eventCount
        self.mismatches = mismatches
    }
}
