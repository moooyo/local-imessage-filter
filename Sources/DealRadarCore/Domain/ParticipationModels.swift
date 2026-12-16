import Foundation
import GRDB

// MARK: - HoldingRecord (GRDB Table: holdings)

public struct HoldingRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "holdings"

    public var id: String
    public var kind: HoldingKind
    public var institution: String
    public var canonicalInstitution: String
    public var name: String
    public var network: CardNetwork?
    public var tier: CardTier?
    public var cardType: CardType?
    public var last4: String?
    public var region: String?
    public var metadataJSON: String
    public var userFieldTsJSON: String = "{}"
    public var userFieldTimestamps: [String: String] {
        get { CoreJSON.decode([String: String].self, from: userFieldTsJSON, default: [:]) }
        set { userFieldTsJSON = CoreJSON.encode(newValue) }
    }
    public var active: Bool
    public var ckSystemFields: Data?
    public var syncDirty: Bool
    public var localRevision: Int64
    public var createdAt: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case institution
        case canonicalInstitution = "canonical_institution"
        case name
        case network
        case tier
        case cardType = "card_type"
        case last4
        case region
        case metadataJSON = "metadata_json"
        case userFieldTsJSON = "user_field_ts_json"
        case active
        case ckSystemFields = "ck_system_fields"
        case syncDirty = "sync_dirty"
        case localRevision = "local_revision"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        kind: HoldingKind,
        institution: String,
        canonicalInstitution: String? = nil,
        name: String,
        network: CardNetwork? = nil,
        tier: CardTier? = nil,
        cardType: CardType? = nil,
        last4: String? = nil,
        region: String? = nil,
        metadataJSON: String = "{}",
        active: Bool = true,
        ckSystemFields: Data? = nil,
        syncDirty: Bool = true,
        localRevision: Int64 = 1,
        createdAt: String = ISO8601Timestamp.string(),
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.kind = kind
        self.institution = institution
        self.canonicalInstitution = canonicalInstitution ?? IssuerRegistry.canonicalName(for: institution)
        self.name = name
        self.network = network
        self.tier = tier
        self.cardType = cardType
        self.last4 = last4
        self.region = region
        self.metadataJSON = metadataJSON
        self.active = active
        self.ckSystemFields = ckSystemFields
        self.syncDirty = syncDirty
        self.localRevision = localRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - ProgressSnapshot & ParticipationRecord (GRDB Table: participations)

public enum LogOrigin: String, Codable, Hashable, CaseIterable, Sendable {
    case manualMac = "manual_mac"
    case manualIphone = "manual_iphone"
    case official
    case screenshot

    /// Direct user entry or user-confirmed screenshot import.
    public var isUserConfirmed: Bool {
        self != .official
    }
}

public struct ProgressSnapshot: Codable, Hashable, Sendable {
    public let id: String
    public let originKey: String?
    public let label: String
    public let value: ScaledQuantity?
    public let progressKind: ProgressKind
    public var isRemainingGap: Bool { progressKind == .remainingGap }
    public var isAchieved: Bool { progressKind == .achieved }
    public let cutoffDate: CivilDate?
    public let origin: LogOrigin
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?

    public init(
        id: String? = nil,
        originKey: String? = nil,
        label: String,
        value: ScaledQuantity? = nil,
        progressKind: ProgressKind = .total,
        cutoffDate: CivilDate? = nil,
        origin: LogOrigin,
        sourceId: String? = nil,
        sourceBlock: String? = nil,
        createdAt: String = ISO8601Timestamp.string(),
        deletedAt: String? = nil
    ) {
        if let id {
            self.id = id
        } else if let originKey {
            self.id = DeterministicUUID.logEntryID(originKey: originKey)
        } else {
            self.id = UUID().uuidString
        }
        self.originKey = originKey
        self.label = label
        self.value = value
        self.progressKind = progressKind
        self.cutoffDate = cutoffDate
        self.origin = origin
        self.sourceId = sourceId
        self.sourceBlock = sourceBlock
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public var mergeKey: String {
        originKey ?? id
    }
}

public struct ParticipationRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "participations"

    public var id: String
    public var offerId: String
    public var periodKey: String
    public var subjectHoldingId: String?
    public var enrollmentState: EnrollmentState
    public var trackingEnabled: Bool
    public var reminderLevel: ReminderLevel
    public var occurrenceStatesJSON: String
    public var personalRemindersJSON: String
    public var quotaUseIdsJSON: String
    public var logsJSON: String
    public var sourceIdsJSON: String
    public var ckSystemFields: Data?
    public var syncDirty: Bool
    public var localRevision: Int64
    public var createdAt: String
    public var aiUpdatedAt: String
    public var userFieldTsJSON: String

    public enum CodingKeys: String, CodingKey {
        case id
        case offerId = "offer_id"
        case periodKey = "period_key"
        case subjectHoldingId = "subject_holding_id"
        case enrollmentState = "enrollment_state"
        case trackingEnabled = "tracking_enabled"
        case reminderLevel = "reminder_level"
        case occurrenceStatesJSON = "occurrence_states_json"
        case personalRemindersJSON = "personal_reminders_json"
        case quotaUseIdsJSON = "quota_use_ids_json"
        case logsJSON = "logs_json"
        case sourceIdsJSON = "source_ids_json"
        case ckSystemFields = "ck_system_fields"
        case syncDirty = "sync_dirty"
        case localRevision = "local_revision"
        case createdAt = "created_at"
        case aiUpdatedAt = "ai_updated_at"
        case userFieldTsJSON = "user_field_ts_json"
    }

    public init(
        id: String? = nil,
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        enrollmentState: EnrollmentState = .notEnrolled,
        trackingEnabled: Bool = false,
        reminderLevel: ReminderLevel = .off,
        occurrenceStates: [String: OccurrenceState] = [:],
        personalReminders: [PersonalReminderTime] = [],
        quotaUseIds: [String] = [],
        logs: [ProgressSnapshot] = [],
        sourceIds: [String] = [],
        ckSystemFields: Data? = nil,
        syncDirty: Bool = true,
        localRevision: Int64 = 1,
        createdAt: String = ISO8601Timestamp.string(),
        aiUpdatedAt: String = ISO8601Timestamp.string(),
        userFieldTs: [String: String] = [:]
    ) {
        self.id = id ?? DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        self.offerId = offerId
        self.periodKey = periodKey
        self.subjectHoldingId = subjectHoldingId
        self.enrollmentState = enrollmentState
        self.trackingEnabled = trackingEnabled
        self.reminderLevel = reminderLevel
        self.occurrenceStatesJSON = CoreJSON.encode(occurrenceStates)
        self.personalRemindersJSON = CoreJSON.encode(personalReminders)
        self.quotaUseIdsJSON = CoreJSON.encode(Self.canonicalQuotaIDs(quotaUseIds))
        self.logsJSON = CoreJSON.encode(logs)
        self.sourceIdsJSON = CoreJSON.encode(Array(Set(sourceIds)).sorted())
        self.ckSystemFields = ckSystemFields
        self.syncDirty = syncDirty
        self.localRevision = localRevision
        self.createdAt = createdAt
        self.aiUpdatedAt = aiUpdatedAt
        self.userFieldTsJSON = CoreJSON.encode(userFieldTs)
    }

    static let trackingFields = ["explicit_join", "tracking_enabled", "reminder_level", "auto_tracked_at",
                                 "auto_track_cleared_at", "campaign_join_at"]

    var latestPlanClock: String? {
        let stamps = userFieldTimestamps
        return Self.trackingFields.compactMap { stamps[$0] }.reduce(nil as String?, FieldClock.latest)
    }

    public var occurrenceStates: [String: OccurrenceState] {
        get { CoreJSON.decode([String: OccurrenceState].self, from: occurrenceStatesJSON, default: [:]) }
        set { occurrenceStatesJSON = CoreJSON.encode(newValue) }
    }

    public var personalReminders: [PersonalReminderTime] {
        get { CoreJSON.decode([PersonalReminderTime].self, from: personalRemindersJSON, default: []) }
        set { personalRemindersJSON = CoreJSON.encode(newValue) }
    }

    public func occurrenceState(for identity: OccurrenceIdentity) -> OccurrenceState? {
        occurrenceStates[identity.stateKey]
    }

    public mutating func setOccurrenceState(
        _ status: EnrollmentState,
        for identity: OccurrenceIdentity,
        now: String = ISO8601Timestamp.string()
    ) {
        var states = occurrenceStates
        states[identity.stateKey] = OccurrenceState(status: status, updatedAt: now)
        occurrenceStates = states
    }

    /// Soft-deletes any unexecuted future personal reminders (e.g. when stopping tracking, C3).
    public mutating func clearUnexecutedPersonalReminders(
        after nowDate: Date = Date(),
        now: String = ISO8601Timestamp.string()
    ) {
        var items = personalReminders
        for idx in items.indices {
            guard items[idx].deletedAt == nil else { continue }
            if let fireDate = ISO8601Timestamp.date(from: items[idx].fireAt), fireDate > nowDate {
                items[idx].enabled = false
                items[idx].deletedAt = now
                items[idx].updatedAt = now
            }
        }
        personalReminders = items
    }

    struct QuotaUse {
        let actionId: String
        let occurredOn: CivilDate?
        var encoded: String { occurredOn.map { "\($0.isoString)::\(actionId)" } ?? actionId }
    }

    public var quotaUseIds: [String] {
        get { CoreJSON.decode([String].self, from: quotaUseIdsJSON, default: []) }
        set { quotaUseIdsJSON = CoreJSON.encode(Self.canonicalQuotaIDs(newValue)) }
    }

    // A date belongs to the action, not its identity. Opaque IDs may themselves contain colons.
    static func parseQuotaUse(_ raw: String) -> QuotaUse {
        let prefix = String(raw.prefix(10))
        guard raw.count > 12, raw.dropFirst(10).hasPrefix("::"),
              let day = CivilDate(isoString: prefix), day.isoString == prefix, isValidCalendarDate(day) else {
            return QuotaUse(actionId: raw, occurredOn: nil)
        }
        return QuotaUse(actionId: String(raw.dropFirst(12)), occurredOn: day)
    }

    static func isValidCalendarDate(_ day: CivilDate) -> Bool {
        guard let bounds = CalendarPlanner.monthBounds(year: day.year, month: day.month) else { return false }
        return day >= bounds.start && day <= bounds.end
    }

    // Prefer dated evidence over an undated retry, then the earliest date regardless of merge order.
    static func resolvedQuotaUses(from ids: [String]) -> [QuotaUse] {
        var byAction: [String: QuotaUse] = [:]
        for raw in ids {
            let use = parseQuotaUse(raw)
            guard !use.actionId.isEmpty else { continue }
            if let previous = byAction[use.actionId] {
                guard let day = use.occurredOn, previous.occurredOn.map({ day < $0 }) ?? true else { continue }
            }
            byAction[use.actionId] = use
        }
        return Array(byAction.values)
    }

    private static func canonicalQuotaIDs(_ ids: [String]) -> [String] {
        resolvedQuotaUses(from: ids).map(\.encoded).sorted()
    }

    // Ordinary proof links are additive. Only an undo and a later re-attachment need a clock.
    mutating func setEnrollmentSource(_ id: String, present: Bool, now: String) {
        var ids = Set(sourceIds)
        guard ids.contains(id) != present else { return }
        if present { ids.insert(id) } else { ids.remove(id) }
        sourceIds = ids.sorted()
        let key = "enrollment_source:" + id
        if !present || userFieldTimestamps[key] != nil {
            userFieldTimestamps[key] = FieldClock.next(now, after: userFieldTimestamps[key])
        }
    }

    mutating func appendProgress(_ snapshot: ProgressSnapshot) {
        logs = SyncMergeRules.mergeProgressLogs(logs, [snapshot])
        if let id = snapshot.sourceId { sourceIds = Set(sourceIds + [id]).sorted() }
    }

    public var logs: [ProgressSnapshot] {
        get { CoreJSON.decode([ProgressSnapshot].self, from: logsJSON, default: []) }
        set { logsJSON = CoreJSON.encode(newValue) }
    }

    public var sourceIds: [String] {
        get { CoreJSON.decode([String].self, from: sourceIdsJSON, default: []) }
        set { sourceIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var userFieldTimestamps: [String: String] {
        get { CoreJSON.decode([String: String].self, from: userFieldTsJSON, default: [:]) }
        set { userFieldTsJSON = CoreJSON.encode(newValue) }
    }
}

// MARK: - User profile

public struct UserProfileRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "user_profile"
    public static let defaultID = "default"

    public var id: String
    public var catalogInitialized: Bool
    public var primaryReminderDevice: PrimaryReminderDevice
    public var quietStartHour: Int
    public var quietEndHour: Int
    public var daytimeReminderHour: Int
    public var ckSystemFields: Data?
    public var syncDirty: Bool
    public var localRevision: Int64
    public var userFieldTsJSON: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case catalogInitialized = "catalog_initialized"
        case primaryReminderDevice = "primary_reminder_device"
        case quietStartHour = "quiet_start_hour"
        case quietEndHour = "quiet_end_hour"
        case daytimeReminderHour = "daytime_reminder_hour"
        case ckSystemFields = "ck_system_fields"
        case syncDirty = "sync_dirty"
        case localRevision = "local_revision"
        case userFieldTsJSON = "user_field_ts_json"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UserProfileRecord.defaultID,
        catalogInitialized: Bool = false,
        primaryReminderDevice: PrimaryReminderDevice = .auto,
        quietStartHour: Int = 23,
        quietEndHour: Int = 8,
        daytimeReminderHour: Int = 10,
        ckSystemFields: Data? = nil,
        syncDirty: Bool = true,
        localRevision: Int64 = 1,
        userFieldTs: [String: String] = [:],
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.catalogInitialized = catalogInitialized
        self.primaryReminderDevice = primaryReminderDevice
        self.quietStartHour = quietStartHour
        self.quietEndHour = quietEndHour
        self.daytimeReminderHour = max(0, min(23, daytimeReminderHour))
        self.ckSystemFields = ckSystemFields
        self.syncDirty = syncDirty
        self.localRevision = localRevision
        self.userFieldTsJSON = CoreJSON.encode(userFieldTs)
        self.updatedAt = updatedAt
    }

    public var userFieldTimestamps: [String: String] {
        get { CoreJSON.decode([String: String].self, from: userFieldTsJSON, default: [:]) }
        set { userFieldTsJSON = CoreJSON.encode(newValue) }
    }
}
