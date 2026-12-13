import Foundation
import GRDB

/// Shared GRDB persistence defaults ensuring canonical TEXT UUIDs and numeric REAL Unix timestamps.
public protocol DealRadarGRDBRow: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {}

public protocol DealRadarMutableGRDBRow: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {}

public extension DealRadarGRDBRow {
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }
}

public extension DealRadarMutableGRDBRow {
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }
}

// MARK: - 1. kv_store

public struct KVStoreRow: DealRadarGRDBRow {
    public static let databaseTableName = "kv_store"

    public var key: String
    public var value: Data
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case key
        case value
        case updatedAt = "updated_at"
    }

    public init(key: String, value: Data, updatedAt: Date = Date()) {
        self.key = key
        self.value = value
        self.updatedAt = updatedAt
    }
}

// MARK: - 2. attachments

public struct AttachmentRow: DealRadarGRDBRow {
    public static let databaseTableName = "attachments"

    public var sha256: String
    public var fileExt: String
    public var byteSize: Int64
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var createdAt: Date
    public var lastAccessedAt: Date
    public var ckUploadedAt: Date?

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case sha256
        case fileExt = "file_ext"
        case byteSize = "byte_size"
        case pixelWidth = "pixel_width"
        case pixelHeight = "pixel_height"
        case createdAt = "created_at"
        case lastAccessedAt = "last_accessed_at"
        case ckUploadedAt = "ck_uploaded_at"
    }

    public init(
        sha256: String,
        fileExt: String = "jpg",
        byteSize: Int64,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        createdAt: Date = Date(),
        lastAccessedAt: Date = Date(),
        ckUploadedAt: Date? = nil
    ) {
        self.sha256 = sha256
        self.fileExt = fileExt
        self.byteSize = byteSize
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
        self.ckUploadedAt = ckUploadedAt
    }
}

// MARK: - 3. deals

public struct DealRow: DealRadarMutableGRDBRow {
    public static let databaseTableName = "deals"

    /// Auto-assigned `INTEGER PRIMARY KEY` backing `deals_fts(content_rowid)`.
    public var ftsRowID: Int64?
    public var id: UUID
    public var offerKind: String
    public var domain: String
    public var issuerName: String
    public var title: String
    public var benefitSummary: String
    public var regionScope: String
    public var conditionsJSON: String
    public var conditions: String
    public var actionValues: String
    public var startTime: Date?
    public var expireTime: Date?
    public var rawTimeText: String
    public var lifecycleState: String
    public var lifecycleChangedAt: Date?
    public var restoreEpoch: Int
    public var confidence: Double
    public var needsReview: Bool
    public var aiReason: String
    public var isRead: Bool
    public var userEdited: Bool
    public var sourceKind: String
    public var sender: String
    public var sourceMessageID: String?
    public var contentHash: String
    public var rawText: String
    public var ocrText: String
    public var discoveredAt: Date
    public var updatedAt: Date
    public var hlcTimestamp: String
    public var isDeleted: Bool
    public var deletedAt: Date?
    public var mergedIntoID: UUID?

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case ftsRowID = "fts_rowid"
        case id
        case offerKind = "offer_kind"
        case domain
        case issuerName = "issuer_name"
        case title
        case benefitSummary = "benefit_summary"
        case regionScope = "region_scope"
        case conditionsJSON = "conditions_json"
        case conditions
        case actionValues = "action_values"
        case startTime = "start_time"
        case expireTime = "expire_time"
        case rawTimeText = "raw_time_text"
        case lifecycleState = "lifecycle_state"
        case lifecycleChangedAt = "lifecycle_changed_at"
        case restoreEpoch = "restore_epoch"
        case confidence
        case needsReview = "needs_review"
        case aiReason = "ai_reason"
        case isRead = "is_read"
        case userEdited = "user_edited"
        case sourceKind = "source_kind"
        case sender
        case sourceMessageID = "source_message_id"
        case contentHash = "content_hash"
        case rawText = "raw_text"
        case ocrText = "ocr_text"
        case discoveredAt = "discovered_at"
        case updatedAt = "updated_at"
        case hlcTimestamp = "hlc_timestamp"
        case isDeleted = "is_deleted"
        case deletedAt = "deleted_at"
        case mergedIntoID = "merged_into_id"
    }

    public init(
        ftsRowID: Int64? = nil,
        id: UUID,
        offerKind: String,
        domain: String,
        issuerName: String,
        title: String,
        benefitSummary: String = "",
        regionScope: String = RegionExtractor.nationalScope,
        conditionsJSON: String = "[]",
        conditions: String = "",
        actionValues: String = "",
        startTime: Date? = nil,
        expireTime: Date? = nil,
        rawTimeText: String = "",
        lifecycleState: String,
        lifecycleChangedAt: Date? = nil,
        restoreEpoch: Int = 0,
        confidence: Double = 0.85,
        needsReview: Bool = false,
        aiReason: String = "",
        isRead: Bool = false,
        userEdited: Bool = false,
        sourceKind: String = "messages",
        sender: String = "",
        sourceMessageID: String? = nil,
        contentHash: String = "",
        rawText: String = "",
        ocrText: String = "",
        discoveredAt: Date = Date(),
        updatedAt: Date = Date(),
        hlcTimestamp: String,
        isDeleted: Bool = false,
        deletedAt: Date? = nil,
        mergedIntoID: UUID? = nil
    ) {
        self.ftsRowID = ftsRowID
        self.id = id
        self.offerKind = offerKind
        self.domain = domain
        self.issuerName = issuerName
        self.title = title
        self.benefitSummary = benefitSummary
        self.regionScope = RegionExtractor.normalize(regionScope)
        self.conditionsJSON = conditionsJSON
        self.conditions = conditions
        self.actionValues = actionValues
        self.startTime = startTime
        self.expireTime = expireTime
        self.rawTimeText = rawTimeText
        self.lifecycleState = lifecycleState
        self.lifecycleChangedAt = lifecycleChangedAt
        self.restoreEpoch = restoreEpoch
        self.confidence = confidence
        self.needsReview = needsReview
        self.aiReason = aiReason
        self.isRead = isRead
        self.userEdited = userEdited
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.contentHash = contentHash
        self.rawText = rawText
        self.ocrText = ocrText
        self.discoveredAt = discoveredAt
        self.updatedAt = updatedAt
        self.hlcTimestamp = hlcTimestamp
        self.isDeleted = isDeleted
        self.deletedAt = deletedAt
        self.mergedIntoID = mergedIntoID
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        ftsRowID = inserted.rowID
    }

    /// Safely inserts or updates a `deals` row WITHOUT ever invoking `INSERT OR REPLACE`,
    /// preserving the immutable `fts_rowid` and preventing `ON DELETE CASCADE` wipes on child tables.
    public mutating func upsertPreservingRowID(in db: Database) throws {
        if let existingRowID = try Int64.fetchOne(
            db,
            sql: "SELECT fts_rowid FROM deals WHERE id = ?",
            arguments: [id.uuidString]
        ) {
            self.ftsRowID = existingRowID
            // Preserve trigger-maintained `action_values` when callers pass an empty default.
            if actionValues.isEmpty,
               let existingActionValues = try String.fetchOne(
                   db,
                   sql: "SELECT action_values FROM deals WHERE fts_rowid = ?",
                   arguments: [existingRowID]
               ) {
                self.actionValues = existingActionValues
            }
            try update(db)
        } else {
            self.ftsRowID = nil
            try insert(db)
            if self.ftsRowID == nil {
                self.ftsRowID = db.lastInsertedRowID
            }
        }
    }
}

// MARK: - 4. campaign_rules

public struct CampaignRuleRow: DealRadarGRDBRow {
    public static let databaseTableName = "campaign_rules"

    public var dealID: UUID
    public var recurrence: String
    public var recurrenceNote: String
    public var timezoneID: String
    public var progressUnit: String
    public var targetValue: Double
    public var activePeriodKey: String
    public var verifiedValue: Double
    public var verifiedAsOf: Date?
    public var estimatedDelta: Double
    public var currentValue: Double
    public var rewardDescription: String
    public var payoutTiming: String
    public var expectedPayoutAt: Date?
    public var autoMatchRulesJSON: String?
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case dealID = "deal_id"
        case recurrence
        case recurrenceNote = "recurrence_note"
        case timezoneID = "timezone_id"
        case progressUnit = "progress_unit"
        case targetValue = "target_value"
        case activePeriodKey = "active_period_key"
        case verifiedValue = "verified_value"
        case verifiedAsOf = "verified_as_of"
        case estimatedDelta = "estimated_delta"
        case currentValue = "current_value"
        case rewardDescription = "reward_description"
        case payoutTiming = "payout_timing"
        case expectedPayoutAt = "expected_payout_at"
        case autoMatchRulesJSON = "auto_match_rules_json"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        dealID: UUID,
        recurrence: String = "one_time",
        recurrenceNote: String = "",
        timezoneID: String = "Asia/Shanghai",
        progressUnit: String = "checklist",
        targetValue: Double = 0,
        activePeriodKey: String = "once",
        verifiedValue: Double = 0,
        verifiedAsOf: Date? = nil,
        estimatedDelta: Double = 0,
        currentValue: Double = 0,
        rewardDescription: String = "",
        payoutTiming: String = "",
        expectedPayoutAt: Date? = nil,
        autoMatchRulesJSON: String? = nil,
        hlcTimestamp: String
    ) {
        self.dealID = dealID
        self.recurrence = recurrence
        self.recurrenceNote = recurrenceNote
        self.timezoneID = timezoneID
        self.progressUnit = progressUnit
        self.targetValue = targetValue
        self.activePeriodKey = activePeriodKey
        self.verifiedValue = verifiedValue
        self.verifiedAsOf = verifiedAsOf
        self.estimatedDelta = estimatedDelta
        self.currentValue = currentValue
        self.rewardDescription = rewardDescription
        self.payoutTiming = payoutTiming
        self.expectedPayoutAt = expectedPayoutAt
        self.autoMatchRulesJSON = autoMatchRulesJSON
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 5. campaign_tiers

public struct CampaignTierRow: DealRadarGRDBRow {
    public static let databaseTableName = "campaign_tiers"

    public var id: UUID
    public var dealID: UUID
    public var targetValue: Double
    public var rewardDescription: String
    public var sortOrder: Int
    public var isDeleted: Bool
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case targetValue = "target_value"
        case rewardDescription = "reward_description"
        case sortOrder = "sort_order"
        case isDeleted = "is_deleted"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        targetValue: Double,
        rewardDescription: String,
        sortOrder: Int = 0,
        isDeleted: Bool = false,
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.targetValue = targetValue
        self.rewardDescription = rewardDescription
        self.sortOrder = sortOrder
        self.isDeleted = isDeleted
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 6. campaign_cycles

public struct CampaignCycleRow: DealRadarGRDBRow {
    public static let databaseTableName = "campaign_cycles"

    public var id: UUID
    public var dealID: UUID
    public var periodKey: String
    public var completedAt: Date
    public var finalValue: Double
    public var targetValue: Double
    public var lifecycleAtClose: String
    public var earnedValueCNY: Double?
    public var earnedSummary: String
    public var note: String
    public var isDeleted: Bool
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case periodKey = "period_key"
        case completedAt = "completed_at"
        case finalValue = "final_value"
        case targetValue = "target_value"
        case lifecycleAtClose = "lifecycle_at_close"
        case earnedValueCNY = "earned_value_cny"
        case earnedSummary = "earned_summary"
        case note
        case isDeleted = "is_deleted"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        completedAt: Date = Date(),
        finalValue: Double,
        targetValue: Double,
        lifecycleAtClose: String,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = "",
        isDeleted: Bool = false,
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.periodKey = periodKey
        self.completedAt = completedAt
        self.finalValue = finalValue
        self.targetValue = targetValue
        self.lifecycleAtClose = lifecycleAtClose
        self.earnedValueCNY = earnedValueCNY
        self.earnedSummary = earnedSummary
        self.note = note
        self.isDeleted = isDeleted
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 7. campaign_progress_events

public struct CampaignProgressEventRow: DealRadarGRDBRow {
    public static let databaseTableName = "campaign_progress_events"

    public var id: UUID
    public var dealID: UUID
    public var periodKey: String
    public var kind: String
    public var effectiveAt: Date
    public var asOf: Date?
    public var signedDelta: Double?
    public var authoritativeValue: Double?
    public var origin: String
    public var transactionEventID: UUID?
    public var note: String
    public var sourceLabel: String
    public var isExcluded: Bool
    public var createdAt: Date
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case periodKey = "period_key"
        case kind
        case effectiveAt = "effective_at"
        case asOf = "as_of"
        case signedDelta = "signed_delta"
        case authoritativeValue = "authoritative_value"
        case origin
        case transactionEventID = "transaction_event_id"
        case note
        case sourceLabel = "source_label"
        case isExcluded = "is_excluded"
        case createdAt = "created_at"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String = "once",
        kind: String,
        effectiveAt: Date,
        asOf: Date? = nil,
        signedDelta: Double? = nil,
        authoritativeValue: Double? = nil,
        origin: String,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        isExcluded: Bool = false,
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.periodKey = periodKey
        self.kind = kind
        self.effectiveAt = effectiveAt
        self.asOf = asOf
        self.signedDelta = signedDelta
        self.authoritativeValue = authoritativeValue
        self.origin = origin
        self.transactionEventID = transactionEventID
        self.note = note
        self.sourceLabel = sourceLabel
        self.isExcluded = isExcluded
        self.createdAt = createdAt
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 8. action_entries

public struct ActionEntryRow: DealRadarGRDBRow {
    public static let databaseTableName = "action_entries"

    public var id: UUID
    public var dealID: UUID
    public var kind: String
    public var label: String
    public var value: String
    public var normalizedKey: String
    public var isShortURL: Bool
    public var verifiedInSource: Bool
    public var attachmentSHA256: String?
    public var sortOrder: Int
    public var isDeleted: Bool
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case kind
        case label
        case value
        case normalizedKey = "normalized_key"
        case isShortURL = "is_short_url"
        case verifiedInSource = "verified_in_source"
        case attachmentSHA256 = "attachment_sha256"
        case sortOrder = "sort_order"
        case isDeleted = "is_deleted"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        kind: String,
        label: String,
        value: String,
        normalizedKey: String? = nil,
        isShortURL: Bool = false,
        verifiedInSource: Bool = true,
        attachmentSHA256: String? = nil,
        sortOrder: Int = 0,
        isDeleted: Bool = false,
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.kind = kind
        self.label = label
        self.value = value
        self.normalizedKey = normalizedKey ?? "\(kind)::\(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        self.isShortURL = isShortURL
        self.verifiedInSource = verifiedInSource
        self.attachmentSHA256 = isDeleted ? nil : attachmentSHA256
        self.sortOrder = sortOrder
        self.isDeleted = isDeleted
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 9. associated_sources

public struct AssociatedSourceRow: DealRadarGRDBRow {
    public static let databaseTableName = "associated_sources"

    public var id: UUID
    public var dealID: UUID
    public var sourceKind: String
    public var sender: String
    public var sourceMessageID: String?
    public var contentHash: String
    public var rawText: String
    public var receivedAt: Date
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case sourceKind = "source_kind"
        case sender
        case sourceMessageID = "source_message_id"
        case contentHash = "content_hash"
        case rawText = "raw_text"
        case receivedAt = "received_at"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        sourceKind: String,
        sender: String = "",
        sourceMessageID: String? = nil,
        contentHash: String = "",
        rawText: String = "",
        receivedAt: Date = Date(),
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.contentHash = contentHash
        self.rawText = rawText
        self.receivedAt = receivedAt
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 10. deal_links

public struct DealLinkRow: DealRadarGRDBRow {
    public static let databaseTableName = "deal_links"

    public var campaignDealID: UUID
    public var rewardDealID: UUID
    public var createdAt: Date
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case campaignDealID = "campaign_deal_id"
        case rewardDealID = "reward_deal_id"
        case createdAt = "created_at"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(campaignDealID: UUID, rewardDealID: UUID, createdAt: Date = Date(), hlcTimestamp: String) {
        self.campaignDealID = campaignDealID
        self.rewardDealID = rewardDealID
        self.createdAt = createdAt
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 11. deal_attachments

public struct DealAttachmentRow: DealRadarGRDBRow {
    public static let databaseTableName = "deal_attachments"

    public var dealID: UUID
    public var attachmentSHA256: String
    public var sortOrder: Int
    public var isDeleted: Bool
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case dealID = "deal_id"
        case attachmentSHA256 = "attachment_sha256"
        case sortOrder = "sort_order"
        case isDeleted = "is_deleted"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(
        dealID: UUID,
        attachmentSHA256: String,
        sortOrder: Int = 0,
        isDeleted: Bool = false,
        hlcTimestamp: String
    ) {
        self.dealID = dealID
        self.attachmentSHA256 = attachmentSHA256
        self.sortOrder = sortOrder
        self.isDeleted = isDeleted
        self.hlcTimestamp = hlcTimestamp
    }
}

// MARK: - 12. outbox_tasks & outbox_task_attachments

public struct OutboxTaskRow: DealRadarGRDBRow {
    public static let databaseTableName = "outbox_tasks"

    public var id: UUID
    public var intent: String
    public var targetCampaignID: UUID?
    public var rawText: String
    public var sourceNote: String
    public var state: String
    public var retryCount: Int
    public var lastError: String?
    public var createdAt: Date
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case intent
        case targetCampaignID = "target_campaign_id"
        case rawText = "raw_text"
        case sourceNote = "source_note"
        case state
        case retryCount = "retry_count"
        case lastError = "last_error"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: UUID = UUID(),
        intent: String,
        targetCampaignID: UUID? = nil,
        rawText: String = "",
        sourceNote: String = "",
        state: String = "queued",
        retryCount: Int = 0,
        lastError: String? = nil,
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
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct OutboxTaskAttachmentRow: DealRadarGRDBRow {
    public static let databaseTableName = "outbox_task_attachments"

    public var taskID: UUID
    public var attachmentSHA256: String
    public var sortOrder: Int

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case taskID = "task_id"
        case attachmentSHA256 = "attachment_sha256"
        case sortOrder = "sort_order"
    }

    public init(taskID: UUID, attachmentSHA256: String, sortOrder: Int = 0) {
        self.taskID = taskID
        self.attachmentSHA256 = attachmentSHA256
        self.sortOrder = sortOrder
    }
}

// MARK: - 13. deal_sync_state

public struct DealSyncStateRow: DealRadarGRDBRow {
    public static let databaseTableName = "deal_sync_state"

    public var dealID: UUID
    public var syncDirty: Bool
    public var ckSystemFields: Data?
    public var lastSyncedManifest: String?
    public var dedupCheckedHLC: String?

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case dealID = "deal_id"
        case syncDirty = "sync_dirty"
        case ckSystemFields = "ck_system_fields"
        case lastSyncedManifest = "last_synced_manifest"
        case dedupCheckedHLC = "dedup_checked_hlc"
    }

    public init(
        dealID: UUID,
        syncDirty: Bool = true,
        ckSystemFields: Data? = nil,
        lastSyncedManifest: String? = nil,
        dedupCheckedHLC: String? = nil
    ) {
        self.dealID = dealID
        self.syncDirty = syncDirty
        self.ckSystemFields = ckSystemFields
        self.lastSyncedManifest = lastSyncedManifest
        self.dedupCheckedHLC = dedupCheckedHLC
    }
}

// MARK: - 14. user_cards, transaction_events, transaction_matches

public struct UserCardRow: DealRadarGRDBRow {
    public static let databaseTableName = "user_cards"

    public var id: UUID
    public var issuerName: String
    public var cardLast4: String
    public var cardKind: String
    public var network: String?
    public var productName: String
    public var isActive: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case issuerName = "issuer_name"
        case cardLast4 = "card_last4"
        case cardKind = "card_kind"
        case network
        case productName = "product_name"
        case isActive = "is_active"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: UUID = UUID(),
        issuerName: String,
        cardLast4: String,
        cardKind: String = "unknown",
        network: String? = nil,
        productName: String = "",
        isActive: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.issuerName = issuerName
        self.cardLast4 = cardLast4
        self.cardKind = cardKind
        self.network = network
        self.productName = productName
        self.isActive = isActive
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct TransactionEventRow: DealRadarGRDBRow {
    public static let databaseTableName = "transaction_events"

    public var id: UUID
    public var issuerName: String
    public var cardLast4: String?
    public var cardKind: String
    public var matchedCardID: UUID?
    public var transactionTime: Date
    public var amount: Double
    public var currency: String
    public var direction: String
    public var channel: String
    public var merchantName: String?
    public var sourceMessageID: String
    public var dedupHash: String
    public var sanitizedSnippet: String
    public var confidence: Double
    public var extractionMethod: String
    public var createdAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case issuerName = "issuer_name"
        case cardLast4 = "card_last4"
        case cardKind = "card_kind"
        case matchedCardID = "matched_card_id"
        case transactionTime = "transaction_time"
        case amount
        case currency
        case direction
        case channel
        case merchantName = "merchant_name"
        case sourceMessageID = "source_message_id"
        case dedupHash = "dedup_hash"
        case sanitizedSnippet = "sanitized_snippet"
        case confidence
        case extractionMethod = "extraction_method"
        case createdAt = "created_at"
    }

    public init(
        id: UUID = UUID(),
        issuerName: String,
        cardLast4: String? = nil,
        cardKind: String = "unknown",
        matchedCardID: UUID? = nil,
        transactionTime: Date,
        amount: Double,
        currency: String = "CNY",
        direction: String = "debit",
        channel: String = "unknown",
        merchantName: String? = nil,
        sourceMessageID: String,
        dedupHash: String,
        sanitizedSnippet: String = "",
        confidence: Double = 0.95,
        extractionMethod: String = "deterministic",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.issuerName = issuerName
        self.cardLast4 = cardLast4
        self.cardKind = cardKind
        self.matchedCardID = matchedCardID
        self.transactionTime = transactionTime
        self.amount = amount
        self.currency = currency
        self.direction = direction
        self.channel = channel
        self.merchantName = merchantName
        self.sourceMessageID = sourceMessageID
        self.dedupHash = dedupHash
        self.sanitizedSnippet = sanitizedSnippet
        self.confidence = confidence
        self.extractionMethod = extractionMethod
        self.createdAt = createdAt
    }
}

public struct TransactionMatchRow: DealRadarGRDBRow {
    public static let databaseTableName = "transaction_matches"

    public var id: UUID
    public var transactionID: UUID
    public var dealID: UUID
    public var periodKey: String
    public var deltaValue: Double
    public var unit: String
    public var status: String
    public var progressEventID: UUID?
    public var matchedAt: Date
    public var reason: String
    public var transactionDedupHash: String?
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case transactionID = "transaction_id"
        case dealID = "deal_id"
        case periodKey = "period_key"
        case deltaValue = "delta_value"
        case unit
        case status
        case progressEventID = "progress_event_id"
        case matchedAt = "matched_at"
        case reason
        case transactionDedupHash = "transaction_dedup_hash"
        case updatedAt = "updated_at"
    }

    public init(
        id: UUID = UUID(),
        transactionID: UUID,
        dealID: UUID,
        periodKey: String,
        deltaValue: Double,
        unit: String,
        status: String,
        progressEventID: UUID? = nil,
        matchedAt: Date = Date(),
        reason: String = "",
        transactionDedupHash: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.transactionID = transactionID
        self.dealID = dealID
        self.periodKey = periodKey
        self.deltaValue = deltaValue
        self.unit = unit
        self.status = status
        self.progressEventID = progressEventID
        self.matchedAt = matchedAt
        self.reason = reason
        self.transactionDedupHash = transactionDedupHash
        self.updatedAt = updatedAt
    }
}

// MARK: - 15. ai_feedback_records

public struct AIFeedbackRow: DealRadarGRDBRow {
    public static let databaseTableName = "ai_feedback_records"

    public var id: UUID
    public var dealID: UUID?
    public var snippet: String
    public var normalizedText: String
    public var isDeal: Bool
    public var issuerName: String
    public var domain: String
    public var offerKind: String
    public var correctionKind: String
    public var failedStage: String?
    public var offendingRuleID: String?
    public var createdAt: Date
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case dealID = "deal_id"
        case snippet
        case normalizedText = "normalized_text"
        case isDeal = "is_deal"
        case issuerName = "issuer_name"
        case domain
        case offerKind = "offer_kind"
        case correctionKind = "correction_kind"
        case failedStage = "failed_stage"
        case offendingRuleID = "offending_rule_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID? = nil,
        snippet: String,
        normalizedText: String,
        isDeal: Bool,
        issuerName: String,
        domain: String,
        offerKind: String,
        correctionKind: String,
        failedStage: String? = nil,
        offendingRuleID: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.dealID = dealID
        self.snippet = snippet
        self.normalizedText = normalizedText
        self.isDeal = isDeal
        self.issuerName = issuerName
        self.domain = domain
        self.offerKind = offerKind
        self.correctionKind = correctionKind
        self.failedStage = failedStage
        self.offendingRuleID = offendingRuleID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 16. scan_logs & scan_log_attachments

public struct ScanLogRow: DealRadarGRDBRow {
    public static let databaseTableName = "scan_logs"

    public var id: UUID
    public var timestamp: Date
    public var messageDate: Date?
    public var sourceKind: String
    public var sender: String
    public var sourceMessageID: String?
    public var contentHash: String
    public var snippet: String
    public var rawText: String
    public var outcome: String
    public var aiReason: String
    public var errorMessage: String?
    public var providerName: String
    public var linkedDealID: UUID?
    public var stateAction: String?
    public var routingTier: String?
    public var auditTraceJSON: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case timestamp
        case messageDate = "message_date"
        case sourceKind = "source_kind"
        case sender
        case sourceMessageID = "source_message_id"
        case contentHash = "content_hash"
        case snippet
        case rawText = "raw_text"
        case outcome
        case aiReason = "ai_reason"
        case errorMessage = "error_message"
        case providerName = "provider_name"
        case linkedDealID = "linked_deal_id"
        case stateAction = "state_action"
        case routingTier = "routing_tier"
        case auditTraceJSON = "audit_trace_json"
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        messageDate: Date? = nil,
        sourceKind: String,
        sender: String = "",
        sourceMessageID: String? = nil,
        contentHash: String = "",
        snippet: String = "",
        rawText: String = "",
        outcome: String,
        aiReason: String = "",
        errorMessage: String? = nil,
        providerName: String = "",
        linkedDealID: UUID? = nil,
        stateAction: String? = nil,
        routingTier: String? = nil,
        auditTraceJSON: String = "[]"
    ) {
        self.id = id
        self.timestamp = timestamp
        self.messageDate = messageDate
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.contentHash = contentHash
        self.snippet = snippet
        self.rawText = rawText
        self.outcome = outcome
        self.aiReason = aiReason
        self.errorMessage = errorMessage
        self.providerName = providerName
        self.linkedDealID = linkedDealID
        self.stateAction = stateAction
        self.routingTier = routingTier
        self.auditTraceJSON = auditTraceJSON
    }
}

public struct ScanLogAttachmentRow: DealRadarGRDBRow {
    public static let databaseTableName = "scan_log_attachments"

    public var scanLogID: UUID
    public var attachmentSHA256: String
    public var sortOrder: Int

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case scanLogID = "scan_log_id"
        case attachmentSHA256 = "attachment_sha256"
        case sortOrder = "sort_order"
    }

    public init(scanLogID: UUID, attachmentSHA256: String, sortOrder: Int = 0) {
        self.scanLogID = scanLogID
        self.attachmentSHA256 = attachmentSHA256
        self.sortOrder = sortOrder
    }
}

// MARK: - 18. Airline Mileage Accounts, Expiry Batches & Events

public struct MileageAccountRow: DealRadarGRDBRow {
    public static let databaseTableName = "mileage_accounts"

    public var id: UUID
    public var issuerName: String
    public var programName: String
    public var unitLabel: String
    public var memberNumberMasked: String
    public var tierName: String
    public var expiryPolicy: String
    public var expiryMonths: Int
    public var verifiedBalance: Double
    public var verifiedAsOf: Date?
    public var estimatedDelta: Double
    public var currentBalance: Double
    public var qualifyingSegments: Double
    public var qualifyingMiles: Double
    public var lastActivityAt: Date?
    public var lastSyncSource: String
    public var sessionStatus: String
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var hlcTimestamp: String?
    public var isDeleted: Bool

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case issuerName = "issuer_name"
        case programName = "program_name"
        case unitLabel = "unit_label"
        case memberNumberMasked = "member_number_masked"
        case tierName = "tier_name"
        case expiryPolicy = "expiry_policy"
        case expiryMonths = "expiry_months"
        case verifiedBalance = "verified_balance"
        case verifiedAsOf = "verified_as_of"
        case estimatedDelta = "estimated_delta"
        case currentBalance = "current_balance"
        case qualifyingSegments = "qualifying_segments"
        case qualifyingMiles = "qualifying_miles"
        case lastActivityAt = "last_activity_at"
        case lastSyncSource = "last_sync_source"
        case sessionStatus = "session_status"
        case notes
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case hlcTimestamp = "hlc_timestamp"
        case isDeleted = "is_deleted"
    }

    public init(from account: MileageAccount) {
        self.id = account.id
        self.issuerName = account.issuerName
        self.programName = account.programName
        self.unitLabel = account.unitLabel
        self.memberNumberMasked = account.memberNumberMasked
        self.tierName = account.tierName
        self.expiryPolicy = account.expiryPolicy.rawValue
        self.expiryMonths = account.expiryMonths
        self.verifiedBalance = account.verifiedBalance
        self.verifiedAsOf = account.verifiedAsOf
        self.estimatedDelta = account.estimatedDelta
        self.currentBalance = account.currentBalance
        self.qualifyingSegments = max(0, account.qualifyingSegments)
        self.qualifyingMiles = max(0, account.qualifyingMiles)
        self.lastActivityAt = account.lastActivityAt
        self.lastSyncSource = account.lastSyncSource.rawValue
        self.sessionStatus = account.sessionStatus.rawValue
        self.notes = account.notes
        self.createdAt = account.createdAt
        self.updatedAt = account.updatedAt
        self.hlcTimestamp = account.hlcTimestamp
        self.isDeleted = account.isDeleted
    }
}

public struct MileageExpiryBatchRow: DealRadarGRDBRow {
    public static let databaseTableName = "mileage_expiry_batches"

    public var id: UUID
    public var accountID: UUID
    public var expireDate: Date
    public var milesAmount: Double
    public var source: String
    public var isResolved: Bool
    public var isDeleted: Bool
    public var note: String
    public var updatedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case accountID = "account_id"
        case expireDate = "expire_date"
        case milesAmount = "miles_amount"
        case source
        case isResolved = "is_resolved"
        case isDeleted = "is_deleted"
        case note
        case updatedAt = "updated_at"
    }

    public init(from batch: MileageExpiryBatch) {
        self.id = batch.id
        self.accountID = batch.accountID
        self.expireDate = batch.expireDate
        self.milesAmount = batch.milesAmount
        self.source = batch.source.rawValue
        self.isResolved = batch.isResolved
        self.isDeleted = batch.isDeleted
        self.note = batch.note
        self.updatedAt = batch.updatedAt
    }
}

public struct MileageEventRow: DealRadarGRDBRow {
    public static let databaseTableName = "mileage_events"

    public var id: UUID
    public var accountID: UUID
    public var kind: String
    public var effectiveAt: Date
    public var asOf: Date?
    public var signedDelta: Double?
    public var authoritativeValue: Double?
    public var source: String
    public var sourceMessageID: String?
    public var sourceLabel: String
    public var note: String
    public var isExcluded: Bool
    public var createdAt: Date
    public var hlcTimestamp: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case accountID = "account_id"
        case kind
        case effectiveAt = "effective_at"
        case asOf = "as_of"
        case signedDelta = "signed_delta"
        case authoritativeValue = "authoritative_value"
        case source
        case sourceMessageID = "source_message_id"
        case sourceLabel = "source_label"
        case note
        case isExcluded = "is_excluded"
        case createdAt = "created_at"
        case hlcTimestamp = "hlc_timestamp"
    }

    public init(from event: MileageEvent) {
        self.id = event.id
        self.accountID = event.accountID
        self.kind = event.kind.rawValue
        self.effectiveAt = event.effectiveAt
        self.asOf = event.asOf
        self.signedDelta = event.signedDelta
        self.authoritativeValue = event.authoritativeValue
        self.source = event.source.rawValue
        self.sourceMessageID = event.sourceMessageID
        self.sourceLabel = event.sourceLabel
        self.note = event.note
        self.isExcluded = event.isExcluded
        self.createdAt = event.createdAt
        self.hlcTimestamp = event.hlcTimestamp
    }
}

public struct CascadeDisagreementRow: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "cascade_disagreements"

    public var id: String
    public var timestamp: Date
    public var sourceSnippet: String
    public var tier1Action: String
    public var tier1Confidence: Double
    public var tier2Action: String
    public var tier2Confidence: Double
    public var escalationReason: String

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case timestamp
        case sourceSnippet = "source_snippet"
        case tier1Action = "tier1_action"
        case tier1Confidence = "tier1_confidence"
        case tier2Action = "tier2_action"
        case tier2Confidence = "tier2_confidence"
        case escalationReason = "escalation_reason"
    }

    public init(id: String = UUID().uuidString, from record: CascadeDisagreementRecord) {
        self.id = id
        self.timestamp = record.timestamp
        self.sourceSnippet = record.sourceSnippet
        self.tier1Action = record.tier1Action.rawValue
        self.tier1Confidence = record.tier1Confidence
        self.tier2Action = record.tier2Action.rawValue
        self.tier2Confidence = record.tier2Confidence
        self.escalationReason = record.escalationReason
    }

    public var asDomainRecord: CascadeDisagreementRecord {
        CascadeDisagreementRecord(
            timestamp: timestamp,
            sourceSnippet: sourceSnippet,
            tier1Action: OfferDecisionActionKind(rawValue: tier1Action) ?? .reject,
            tier1Confidence: tier1Confidence,
            tier2Action: OfferDecisionActionKind(rawValue: tier2Action) ?? .reject,
            tier2Confidence: tier2Confidence,
            escalationReason: escalationReason
        )
    }
}
