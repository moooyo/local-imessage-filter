import Foundation
import GRDB

// MARK: - Entitlement Sub-Models

public enum EntitlementLogKind: String, Codable, Hashable, CaseIterable, Sendable {
    case grant
    case use
    case balanceCheckpoint = "balance_checkpoint"
    case calibration
}

public enum EntitlementOrigin: String, Codable, Hashable, CaseIterable, Sendable {
    case manualMac = "manual_mac"
    case manualIphone = "manual_iphone"
    case official
    case airlineAPI = "airline_api"
}

public struct EntitlementLogEntry: Codable, Hashable, Sendable {
    public let id: String
    public let originKey: String?
    public let kind: EntitlementLogKind
    /// ALWAYS SIGNED at scale = 2 (grant > 0, use < 0, balanceCheckpoint/calibration = absolute balance).
    public let deltaMinorUnits: Int64
    public let unit: MeasureUnit
    public let effectiveAt: String
    public let origin: EntitlementOrigin
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?

    public init(
        id: String? = nil,
        originKey: String? = nil,
        kind: EntitlementLogKind,
        deltaMinorUnits: Int64,
        unit: MeasureUnit,
        effectiveAt: String = ISO8601Timestamp.string(),
        origin: EntitlementOrigin,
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
        self.kind = kind
        // Deterministically enforce sign semantics on construction
        let absUnits = deltaMinorUnits == Int64.min ? Int64.max : abs(deltaMinorUnits)
        switch kind {
        case .use:
            self.deltaMinorUnits = -absUnits
        case .grant:
            self.deltaMinorUnits = absUnits
        case .balanceCheckpoint, .calibration:
            self.deltaMinorUnits = deltaMinorUnits
        }
        self.unit = unit
        self.effectiveAt = effectiveAt
        self.origin = origin
        self.sourceId = sourceId
        self.sourceBlock = sourceBlock
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public static func chronological(_ a: Self, _ b: Self) -> Bool {
        let left = FieldClock.key(a.effectiveAt), right = FieldClock.key(b.effectiveAt)
        if left != right { return left < right }
        let created = FieldClock.key(a.createdAt), other = FieldClock.key(b.createdAt)
        if created != other { return created < other }
        return a.id < b.id
    }

    public var mergeKey: String {
        originKey ?? id
    }
}

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String
    public let quantity: ScaledQuantity
    public let expiresAt: CivilDate?
    public let kind: AirlineValidityKind
    /// Optional stable batch identifier to keep distinct same-date redeemable expiry batches separate.
    public let batchID: String?

    public init(
        label: String,
        quantity: ScaledQuantity,
        expiresAt: CivilDate? = nil,
        kind: AirlineValidityKind = .redeemableExpiry,
        batchID: String? = nil
    ) {
        self.label = label
        self.quantity = quantity
        self.expiresAt = expiresAt
        self.kind = kind
        self.batchID = batchID
    }

    public static func evaluationCutoff(
        label: String = "本期考核截止",
        expiresAt: CivilDate
    ) -> EntitlementBucket {
        EntitlementBucket(
            label: label,
            quantity: ScaledQuantity(minorUnits: 0, unit: .count),
            expiresAt: expiresAt,
            kind: .qualifyingEvaluationCutoff,
            batchID: nil
        )
    }
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: ScaledQuantity?
    public var qualifyingSegments: ScaledQuantity?
    public var lastRefreshedAt: String?
    public var sessionNeedsReauth: Bool
    // An official observation may change validity without changing the last successful reading.
    public var observationAt: String?
    public var redeemableVerifiedAt: String?
    public var calibratedAt: String?
    /// Explicit unified qualification evaluation cutoff (never auto-zeros progress; distinct from tier expiry).
    public var qualifyingEvaluationCutoff: CivilDate?
    /// Elite membership tier expiration date (strictly distinct from qualification evaluation cutoff).
    public var tierExpiresAt: CivilDate?
    /// True after manual balance calibration until the next verified official refresh.
    public var redeemableBatchesPendingVerification: Bool
    /// Optional governing IANA time zone for the airline account's civil calendar dates.
    public var accountTimeZone: String?

    public init(
        programName: String? = nil,
        memberNumber: String? = nil,
        eliteTier: String? = nil,
        qualifyingMiles: ScaledQuantity? = nil,
        qualifyingSegments: ScaledQuantity? = nil,
        lastRefreshedAt: String? = nil,
        sessionNeedsReauth: Bool = false,
        qualifyingEvaluationCutoff: CivilDate? = nil,
        tierExpiresAt: CivilDate? = nil,
        redeemableBatchesPendingVerification: Bool = false,
        accountTimeZone: String? = nil
    ) {
        self.programName = programName
        self.memberNumber = memberNumber
        self.eliteTier = eliteTier
        self.qualifyingMiles = qualifyingMiles
        self.qualifyingSegments = qualifyingSegments
        self.lastRefreshedAt = lastRefreshedAt
        self.sessionNeedsReauth = sessionNeedsReauth
        self.qualifyingEvaluationCutoff = qualifyingEvaluationCutoff
        self.tierExpiresAt = tierExpiresAt
        self.redeemableBatchesPendingVerification = redeemableBatchesPendingVerification
        self.accountTimeZone = accountTimeZone
    }
}

/// Structured reward metadata persisted in `entitlements.metadata_json` for non-airline entitlements.
public struct RewardMetadata: Codable, Hashable, Sendable {
    public var rewardKind: RewardKind?
    public var amountMinorUnits: Int64?
    public var amountUnit: MeasureUnit?
    /// Non-authoritative estimated payout date (never schedules D+1/D+8 overdue checks).
    public var estimatedPayoutDate: String?
    /// Only an automatic settlement records its previous state so a new receipt can reopen it.
    var fulfilledFrom: EntitlementState?
    /// IDs of later-stage entitlements that closed/fulfilled this claimable or promised stage.
    public var fulfilledByIds: [String]?
    /// IDs of prior claimable/promised entitlements closed/fulfilled by this entitlement.
    public var fulfillsIds: [String]?

    public init(
        rewardKind: RewardKind? = nil,
        amountMinorUnits: Int64? = nil,
        amountUnit: MeasureUnit? = nil,
        estimatedPayoutDate: String? = nil,
        fulfilledByIds: [String]? = nil,
        fulfillsIds: [String]? = nil
    ) {
        self.rewardKind = rewardKind
        self.amountMinorUnits = amountMinorUnits
        self.amountUnit = amountUnit
        self.estimatedPayoutDate = estimatedPayoutDate
        self.fulfilledByIds = fulfilledByIds.flatMap { $0.isEmpty ? nil : Array(Set($0)).sorted() }
        self.fulfillsIds = fulfillsIds.flatMap { $0.isEmpty ? nil : Array(Set($0)).sorted() }
    }

    public var isEmpty: Bool {
        rewardKind == nil
            && amountMinorUnits == nil
            && amountUnit == nil
            && estimatedPayoutDate == nil
            && fulfilledFrom == nil
            && (fulfilledByIds ?? []).isEmpty
            && (fulfillsIds ?? []).isEmpty
    }
}

// MARK: - EntitlementRecord (GRDB Table: entitlements)

public struct EntitlementRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "entitlements"

    public var id: String
    public var originKey: String?
    public var family: WalletFamily
    public var issuer: String
    public var canonicalIssuer: String
    public var title: String
    public var valueDisplay: String
    public var credentialCode: String?
    public var entryURL: String?
    public var attachmentsJSON: String
    public var linkedHoldingIdsJSON: String
    public var linkedOfferId: String?
    public var linkedParticipationId: String?
    public var periodKey: String?
    public var issuanceBatchId: String?
    public var expiresAt: String?
    public var expectedPayoutDeadline: String?
    public var bucketsJSON: String
    public var metadataJSON: String
    public var logsJSON: String
    public var state: EntitlementState
    public var muted: Bool
    public var sourceIdsJSON: String
    public var deletedAt: String?
    public var ckSystemFields: Data?
    public var syncDirty: Bool
    public var localRevision: Int64
    public var createdAt: String
    public var systemUpdatedAt: String
    public var userFieldTsJSON: String

    public enum CodingKeys: String, CodingKey {
        case id
        case originKey = "origin_key"
        case family
        case issuer
        case canonicalIssuer = "canonical_issuer"
        case title
        case valueDisplay = "value_display"
        case credentialCode = "credential_code"
        case entryURL = "entry_url"
        case attachmentsJSON = "attachments_json"
        case linkedHoldingIdsJSON = "linked_holding_ids_json"
        case linkedOfferId = "linked_offer_id"
        case linkedParticipationId = "linked_participation_id"
        case periodKey = "period_key"
        case issuanceBatchId = "issuance_batch_id"
        case expiresAt = "expires_at"
        case expectedPayoutDeadline = "expected_payout_deadline"
        case bucketsJSON = "buckets_json"
        case metadataJSON = "metadata_json"
        case logsJSON = "logs_json"
        case state
        case muted
        case sourceIdsJSON = "source_ids_json"
        case deletedAt = "deleted_at"
        case ckSystemFields = "ck_system_fields"
        case syncDirty = "sync_dirty"
        case localRevision = "local_revision"
        case createdAt = "created_at"
        case systemUpdatedAt = "system_updated_at"
        case userFieldTsJSON = "user_field_ts_json"
    }

    public init(
        id: String? = nil,
        originKey: String? = nil,
        family: WalletFamily,
        issuer: String,
        canonicalIssuer: String? = nil,
        title: String,
        valueDisplay: String,
        credentialCode: String? = nil,
        entryURL: String? = nil,
        attachments: [AttachmentRef] = [],
        linkedHoldingIds: [String] = [],
        linkedOfferId: String? = nil,
        linkedParticipationId: String? = nil,
        periodKey: String? = nil,
        issuanceBatchId: String? = nil,
        expiresAt: String? = nil,
        expectedPayoutDeadline: String? = nil,
        buckets: [EntitlementBucket] = [],
        airlineMetadata: AirlineMetadata? = nil,
        rewardMetadata: RewardMetadata? = nil,
        logs: [EntitlementLogEntry] = [],
        state: EntitlementState = .available,
        muted: Bool = false,
        sourceIds: [String] = [],
        deletedAt: String? = nil,
        ckSystemFields: Data? = nil,
        syncDirty: Bool = true,
        localRevision: Int64 = 1,
        createdAt: String = ISO8601Timestamp.string(),
        systemUpdatedAt: String = ISO8601Timestamp.string(),
        userFieldTs: [String: String] = [:]
    ) {
        if let id {
            self.id = id
        } else if let originKey {
            self.id = DeterministicUUID.entitlementID(originKey: originKey)
        } else {
            self.id = UUID().uuidString
        }
        self.originKey = originKey
        self.family = family
        self.issuer = issuer
        self.canonicalIssuer = canonicalIssuer ?? IssuerRegistry.canonicalName(for: issuer)
        self.title = title
        self.valueDisplay = valueDisplay
        self.credentialCode = credentialCode
        self.entryURL = entryURL
        self.attachmentsJSON = CoreJSON.encode(attachments)
        self.linkedHoldingIdsJSON = CoreJSON.encode(Array(Set(linkedHoldingIds)).sorted())
        self.linkedOfferId = linkedOfferId
        self.linkedParticipationId = linkedParticipationId
        self.periodKey = periodKey
        self.issuanceBatchId = issuanceBatchId
        self.expiresAt = expiresAt
        self.expectedPayoutDeadline = expectedPayoutDeadline
        self.bucketsJSON = CoreJSON.encode(buckets)
        if let airlineMetadata {
            self.metadataJSON = CoreJSON.encode(airlineMetadata)
        } else if let rewardMetadata, !rewardMetadata.isEmpty {
            self.metadataJSON = CoreJSON.encode(rewardMetadata)
        } else {
            self.metadataJSON = "{}"
        }
        self.logsJSON = CoreJSON.encode(logs)
        self.state = state
        self.muted = muted
        self.sourceIdsJSON = CoreJSON.encode(Array(Set(sourceIds)).sorted())
        self.deletedAt = deletedAt
        self.ckSystemFields = ckSystemFields
        self.syncDirty = syncDirty
        self.localRevision = localRevision
        self.createdAt = createdAt
        self.systemUpdatedAt = systemUpdatedAt
        self.userFieldTsJSON = CoreJSON.encode(userFieldTs)
    }

    public var attachments: [AttachmentRef] {
        get { CoreJSON.decode([AttachmentRef].self, from: attachmentsJSON, default: []) }
        set { attachmentsJSON = CoreJSON.encode(newValue) }
    }

    public var linkedHoldingIds: [String] {
        get { CoreJSON.decode([String].self, from: linkedHoldingIdsJSON, default: []) }
        set { linkedHoldingIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var buckets: [EntitlementBucket] {
        get { CoreJSON.decode([EntitlementBucket].self, from: bucketsJSON, default: []) }
        set { bucketsJSON = CoreJSON.encode(newValue) }
    }

    public var airlineMetadata: AirlineMetadata {
        get { CoreJSON.decode(AirlineMetadata.self, from: metadataJSON, default: AirlineMetadata()) }
        set { metadataJSON = CoreJSON.encode(newValue) }
    }

    public var rewardMetadata: RewardMetadata {
        get {
            guard family != .pointsMilesAccount else { return RewardMetadata() }
            return CoreJSON.decode(RewardMetadata.self, from: metadataJSON, default: RewardMetadata())
        }
        set {
            guard family != .pointsMilesAccount else { return }
            metadataJSON = newValue.isEmpty ? "{}" : CoreJSON.encode(newValue)
        }
    }

    /// True when this record represents a settled historical cash credit rather than a redeemable voucher.
    public var isCashCredit: Bool {
        state == .credited || rewardMetadata.rewardKind == .cashCredit
    }

    /// True when this record is an active, redeemable wallet voucher instance.
    public var isRedeemableVoucher: Bool {
        deletedAt == nil && family == .voucherInstance && state == .available && !isCashCredit
    }

    // Preserve both replicas' action IDs so each undo targets only its own observation.
    // A single voucher has one economic effect even if both devices observed its use.
    var ledger: [EntitlementLogEntry] {
        get { CoreJSON.decode([EntitlementLogEntry].self, from: logsJSON, default: []) }
        set { logsJSON = CoreJSON.encode(newValue) }
    }

    public var logs: [EntitlementLogEntry] {
        get {
            let entries = ledger
            guard family == .voucherInstance else { return entries }
            var consumed = false
            return entries.filter { entry in
                guard entry.kind == .use, entry.deletedAt == nil else { return true }
                defer { consumed = true }
                return !consumed
            }
        }
        set {
            if family == .voucherInstance {
                ledger = SyncMergeRules.mergeEntitlementLogs(ledger, newValue)
            } else {
                ledger = newValue
            }
        }
    }

    mutating func reconcileVoucherState() {
        guard family == .voucherInstance, !isCashCredit, state == .used || state == .available else { return }
        let uses = ledger.filter { $0.kind == .use }
        guard !uses.isEmpty else { return }
        state = uses.contains { $0.deletedAt == nil } ? .used : .available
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
