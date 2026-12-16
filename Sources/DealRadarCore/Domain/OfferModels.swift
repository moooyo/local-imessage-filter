import Foundation
import GRDB

// MARK: - Offer Sub-Models

public enum EntryKind: String, Codable, Hashable, CaseIterable, Sendable {
    case url
    case passphrase
}

public enum QRPurpose: String, Codable, Hashable, CaseIterable, Sendable {
    case enrollment
    case claim
    case redemption
    case lookup
    case support
    case follow
    case referral
    case reference
    case unknown

    public var isActionablePrimary: Bool {
        switch self {
        case .enrollment, .claim, .redemption: return true
        default: return false
        }
    }

    public var isBlockedFromEntries: Bool {
        switch self {
        case .support, .follow, .referral, .reference, .unknown: return true
        case .enrollment, .claim, .redemption, .lookup: return false
        }
    }
}

public struct OfferEntry: Codable, Hashable, Sendable {
    struct SourceAttribution: Codable, Hashable, Sendable {
        let sourceId: String?
        let label: String
        let purpose: QRPurpose
        let fromPoster: Bool
        let previewTitle: String?
        let previewDescription: String?
        let previewImageHash: String?
    }

    public let kind: EntryKind
    public let value: String
    // Keep the primary contribution once. A derived display row is never a new source on replay.
    private let primary: SourceAttribution
    private let others: [SourceAttribution]?
    var attributions: [SourceAttribution] { [primary] + (others ?? []) }

    public var purpose: QRPurpose { primary.purpose }
    public var sourceId: String? { primary.sourceId }
    public var sourceIDs: Set<String> { Set(attributions.compactMap(\.sourceId)) }
    public var fromPoster: Bool { primary.fromPoster || others?.contains(where: \.fromPoster) == true }
    public var label: String { primary.label.isEmpty ? others?.first { !$0.label.isEmpty }?.label ?? "" : primary.label }
    public var previewTitle: String? { preview(\.previewTitle) }
    public var previewDescription: String? { preview(\.previewDescription) }
    public var previewImageHash: String? { preview(\.previewImageHash) }

    private func preview(_ path: KeyPath<SourceAttribution, String?>) -> String? {
        if let value = primary[keyPath: path], !value.isEmpty { return value }
        return others?.lazy.compactMap { $0[keyPath: path] }.first { !$0.isEmpty }
    }

    public init(
        label: String, kind: EntryKind, value: String, purpose: QRPurpose,
        fromPoster: Bool = false, sourceId: String? = nil, previewTitle: String? = nil,
        previewDescription: String? = nil, previewImageHash: String? = nil
    ) {
        self.kind = kind
        self.value = value
        primary = SourceAttribution(sourceId: sourceId, label: label, purpose: purpose, fromPoster: fromPoster,
                                    previewTitle: previewTitle, previewDescription: previewDescription, previewImageHash: previewImageHash)
        others = nil
    }

    init?(kind: EntryKind, value: String, ranked: [SourceAttribution]) {
        guard let first = ranked.first else { return nil }
        self.kind = kind
        self.value = value
        primary = first
        others = ranked.count > 1 ? Array(ranked.dropFirst()) : nil
    }

    func keepingSources(_ ids: Set<String>) -> OfferEntry? {
        Self(kind: kind, value: value, ranked: attributions.filter { $0.sourceId.map(ids.contains) ?? false })
    }

    func removingSources(_ ids: Set<String>) -> OfferEntry? {
        guard !ids.isEmpty else { return self }
        return Self(kind: kind, value: value, ranked: attributions.filter { !($0.sourceId.map(ids.contains) ?? false) })
    }
}

public enum EvidenceKind: String, Codable, Hashable, CaseIterable, Sendable {
    case official
    case community
    case personal
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public static let maxNoteUTF8Bytes = 2_048

    public let sourceId: String
    public let blockId: String?
    public let kind: EvidenceKind
    public let speaker: String?
    public let note: String
    public let assetHash: String?
    public let regionBBox: [Double]?
    public let observedAt: String
    /// Current offer fields supported by this evidence source (nil when unattributed; never stores historical values).
    var supportedFields: [String]?
    var supportedProviders: [String]?
    var supportedFitClauses: [SingleCardClause]?

    public init(
        sourceId: String,
        blockId: String? = nil,
        kind: EvidenceKind,
        speaker: String? = nil,
        note: String,
        assetHash: String? = nil,
        regionBBox: [Double]? = nil,
        observedAt: String
    ) {
        self.sourceId = sourceId
        self.blockId = blockId
        self.kind = kind
        self.speaker = speaker
        self.note = Self.truncateNote(note)
        self.assetHash = assetHash
        self.regionBBox = regionBBox
        self.observedAt = observedAt
        self.supportedFields = nil
        self.supportedProviders = nil
        self.supportedFitClauses = nil
    }

    func withSupport(
        fields: [String]?,
        providers: [String]? = nil,
        fitClauses: [SingleCardClause]? = nil
    ) -> OfferEvidence {
        var copy = self
        copy.supportedFields = fields.map { Array(Set($0)).sorted() }
        copy.supportedProviders = providers.flatMap { list in
            let normalized = OfferVisibility.normalizeProviderKeys(list)
            return normalized.isEmpty ? nil : normalized
        }
        copy.supportedFitClauses = fitClauses.flatMap { list in
            var unique: [SingleCardClause] = []
            for clause in list where !unique.contains(clause) { unique.append(clause) }
            return unique.isEmpty ? nil : unique
        }
        return copy
    }

    public var dedupKey: String {
        "\(sourceId)::\(blockId ?? "")::\(kind.rawValue)"
    }

    public static func truncateNote(_ raw: String) -> String {
        guard raw.utf8.count > maxNoteUTF8Bytes else { return raw }
        var result = ""
        var bytes = 0
        for ch in raw {
            let count = String(ch).utf8.count
            if bytes + count > maxNoteUTF8Bytes - 3 { break }
            result.append(ch)
            bytes += count
        }
        return result + "..."
    }
}

// MARK: - Split AI FitPredicate vs. User-Confirmed OfferPlanningRules

public struct SingleCardClause: Codable, Hashable, Sendable {
    public let bank: String?
    public let cardType: CardType?
    public let network: CardNetwork?
    public let minTier: CardTier?
    public let specificProduct: String?
    public let region: String?
    public let audience: AudienceScope?

    public init(
        bank: String? = nil,
        cardType: CardType? = nil,
        network: CardNetwork? = nil,
        minTier: CardTier? = nil,
        specificProduct: String? = nil,
        region: String? = nil,
        audience: AudienceScope? = nil
    ) {
        self.bank = bank
        self.cardType = cardType
        self.network = network
        self.minTier = minTier
        self.specificProduct = specificProduct
        self.region = region
        self.audience = audience
    }
}

public struct FitPredicate: Codable, Hashable, Sendable {
    public let clauses: [SingleCardClause]
    public let exclusions: [String]
    public let hasUnmodeledCondition: Bool
    public let unknownNotes: [String]

    public init(
        clauses: [SingleCardClause] = [],
        exclusions: [String] = [],
        hasUnmodeledCondition: Bool = false,
        unknownNotes: [String] = []
    ) {
        self.clauses = clauses
        self.exclusions = exclusions
        self.hasUnmodeledCondition = hasUnmodeledCondition
        self.unknownNotes = unknownNotes
    }
}

public enum EnrollmentMode: String, Codable, Hashable, CaseIterable, Sendable {
    case manual
    case auto
    case none
    case unknown
}

/// Verified signup cycle granularity stored in user-owned `planning_json`,
/// distinct from free-text marketing `OfferRecord.cadence`.
public enum EnrollmentCycle: String, Codable, Hashable, CaseIterable, Sendable {
    case daily
    case weekly
    case monthly
    case quarterly
    case yearly
    case oneTime = "one_time"

    var granularityRank: Int {
        switch self {
        case .daily: return 1
        case .weekly: return 2
        case .monthly: return 3
        case .quarterly: return 4
        case .yearly: return 5
        case .oneTime: return 6
        }
    }
}

public enum QuotaPeriod: String, Codable, Hashable, CaseIterable, Sendable {
    case daily
    case weekly
    case monthly
    case quarterly
    case yearly
    case total
}

public struct PeriodQuota: Codable, Hashable, Sendable {
    public let count: Int
    public let period: QuotaPeriod
    public let resetDay: Int?

    public init(count: Int, period: QuotaPeriod, resetDay: Int? = nil) {
        self.count = count
        self.period = period
        self.resetDay = resetDay
    }
}

public struct SpendTier: Codable, Hashable, Sendable {
    public let threshold: ScaledQuantity
    public let reward: String
    public let highestOnly: Bool

    public init(threshold: ScaledQuantity, reward: String, highestOnly: Bool = true) {
        self.threshold = threshold
        self.reward = reward
        self.highestOnly = highestOnly
    }
}

public struct OfferPlanningRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode?
    /// Explicit verified signup cycle (separate from free-text marketing `cadence`).
    public var enrollmentCycle: EnrollmentCycle?
    public var enrollmentDeadline: String? // ISO civil date or UTC instant
    /// Explicit additional windows only; never infer them from a drop schedule.
    public var additionalEnrollmentDeadlines: [String]?
    public var paymentChannel: String?
    public var validWeekdays: [Int]?
    public var periodQuota: PeriodQuota?
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?

    public init(
        enrollmentMode: EnrollmentMode? = nil,
        enrollmentCycle: EnrollmentCycle? = nil,
        enrollmentDeadline: String? = nil,
        additionalEnrollmentDeadlines: [String]? = nil,
        paymentChannel: String? = nil,
        validWeekdays: [Int]? = nil,
        periodQuota: PeriodQuota? = nil,
        dropSchedule: DropSchedule? = nil,
        tiers: [SpendTier]? = nil
    ) {
        self.enrollmentMode = enrollmentMode
        self.enrollmentCycle = enrollmentCycle
        self.enrollmentDeadline = enrollmentDeadline
        self.additionalEnrollmentDeadlines = additionalEnrollmentDeadlines
        self.paymentChannel = paymentChannel
        self.validWeekdays = validWeekdays
        self.periodQuota = periodQuota
        self.dropSchedule = dropSchedule
        self.tiers = tiers
    }
}

// MARK: - OfferRecord (GRDB Table: offers)

public struct OfferRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "offers"

    public var id: String
    public var issuer: String
    public var canonicalIssuer: String
    public var entityKeysJSON: String
    public var providerKeysJSON: String
    public var title: String
    public var benefit: String
    public var category: OfferCategory
    public var audience: AudienceScope
    public var cadence: String?
    public var deadline: String?
    public var path: String?

    public var fitJSON: String?
    public var fitOverride: FitOverride?
    public var planningJSON: String?

    public var entriesJSON: String
    public var attachmentsJSON: String
    public var evidenceJSON: String
    public var userNotes: String?
    public var aiSummaryMarkdown: String?

    public var splitFromIdsJSON: String
    public var splitFromSourceIdsJSON: String
    public var sourceIdsJSON: String
    public var isDismissed: Bool
    public var isFavorite: Bool
    public var trackedAt: String?
    public var publishedAt: String
    public var deletedAt: String?

    public var ckSystemFields: Data?
    public var syncDirty: Bool
    public var localRevision: Int64
    public var createdAt: String
    public var aiUpdatedAt: String
    public var userFieldTsJSON: String

    public enum CodingKeys: String, CodingKey {
        case id
        case issuer
        case canonicalIssuer = "canonical_issuer"
        case entityKeysJSON = "entity_keys_json"
        case providerKeysJSON = "provider_keys_json"
        case title
        case benefit
        case category
        case audience
        case cadence
        case deadline
        case path
        case fitJSON = "fit_json"
        case fitOverride = "fit_override"
        case planningJSON = "planning_json"
        case entriesJSON = "entries_json"
        case attachmentsJSON = "attachments_json"
        case evidenceJSON = "evidence_json"
        case userNotes = "user_notes"
        case aiSummaryMarkdown = "ai_summary_markdown"
        case splitFromIdsJSON = "split_from_ids_json"
        case splitFromSourceIdsJSON = "split_from_source_ids_json"
        case sourceIdsJSON = "source_ids_json"
        case isDismissed = "is_dismissed"
        case isFavorite = "is_favorite"
        case trackedAt = "tracked_at"
        case publishedAt = "published_at"
        case deletedAt = "deleted_at"
        case ckSystemFields = "ck_system_fields"
        case syncDirty = "sync_dirty"
        case localRevision = "local_revision"
        case createdAt = "created_at"
        case aiUpdatedAt = "ai_updated_at"
        case userFieldTsJSON = "user_field_ts_json"
    }

    public init(
        id: String = UUID().uuidString,
        issuer: String,
        canonicalIssuer: String? = nil,
        entityKeys: [String] = [],
        providerKeys: [String] = [],
        title: String,
        benefit: String,
        category: OfferCategory,
        audience: AudienceScope = .unknown,
        cadence: String? = nil,
        deadline: String? = nil,
        path: String? = nil,
        fitPredicate: FitPredicate? = nil,
        fitOverride: FitOverride? = nil,
        planningRules: OfferPlanningRules? = nil,
        entries: [OfferEntry] = [],
        attachments: [AttachmentRef] = [],
        evidence: [OfferEvidence] = [],
        userNotes: String? = nil,
        aiSummaryMarkdown: String? = nil,
        splitFromIds: [String] = [],
        splitFromSourceIds: [String] = [],
        sourceIds: [String] = [],
        isDismissed: Bool = false,
        isFavorite: Bool = false,
        trackedAt: String? = nil,
        publishedAt: String = ISO8601Timestamp.string(),
        deletedAt: String? = nil,
        ckSystemFields: Data? = nil,
        syncDirty: Bool = true,
        localRevision: Int64 = 1,
        createdAt: String = ISO8601Timestamp.string(),
        aiUpdatedAt: String = ISO8601Timestamp.string(),
        userFieldTs: [String: String] = [:]
    ) {
        self.id = id
        self.issuer = issuer
        self.canonicalIssuer = canonicalIssuer ?? IssuerRegistry.canonicalName(for: issuer)
        self.entityKeysJSON = CoreJSON.encode(entityKeys)
        self.providerKeysJSON = providerKeys.isEmpty ? "[]" : CoreJSON.encode(OfferVisibility.normalizeProviderKeys(providerKeys))
        self.title = title
        self.benefit = benefit
        self.category = category
        self.audience = audience
        self.cadence = cadence
        self.deadline = deadline
        self.path = path
        self.fitJSON = fitPredicate.map { CoreJSON.encode($0) }
        self.fitOverride = fitOverride
        self.planningJSON = planningRules.map { CoreJSON.encode($0) }
        self.entriesJSON = CoreJSON.encode(entries)
        self.attachmentsJSON = CoreJSON.encode(attachments)
        self.evidenceJSON = CoreJSON.encode(evidence)
        self.userNotes = userNotes
        self.aiSummaryMarkdown = aiSummaryMarkdown
        self.splitFromIdsJSON = CoreJSON.encode(splitFromIds)
        self.splitFromSourceIdsJSON = CoreJSON.encode(splitFromSourceIds)
        self.sourceIdsJSON = CoreJSON.encode(sourceIds)
        self.isDismissed = isDismissed
        self.isFavorite = isFavorite
        self.trackedAt = trackedAt
        self.publishedAt = publishedAt
        self.deletedAt = deletedAt
        self.ckSystemFields = ckSystemFields
        self.syncDirty = syncDirty
        self.localRevision = localRevision
        self.createdAt = createdAt
        self.aiUpdatedAt = aiUpdatedAt
        self.userFieldTsJSON = CoreJSON.encode(userFieldTs)
    }

    // MARK: Typed Accessors

    public var entityKeys: [String] {
        get { CoreJSON.decode([String].self, from: entityKeysJSON, default: []) }
        set { entityKeysJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var providerKeys: [String] {
        get { CoreJSON.decode([String].self, from: providerKeysJSON, default: []) }
        set { providerKeysJSON = newValue.isEmpty ? "[]" : CoreJSON.encode(OfferVisibility.normalizeProviderKeys(newValue)) }
    }

    public var fitPredicate: FitPredicate? {
        get { CoreJSON.decodeOptional(FitPredicate.self, from: fitJSON) }
        set { fitJSON = newValue.map { CoreJSON.encode($0) } }
    }

    public var planningRules: OfferPlanningRules? {
        get { CoreJSON.decodeOptional(OfferPlanningRules.self, from: planningJSON) }
        set { planningJSON = newValue.map { CoreJSON.encode($0) } }
    }

    public var entries: [OfferEntry] {
        get { CoreJSON.decode([OfferEntry].self, from: entriesJSON, default: []) }
        set { entriesJSON = CoreJSON.encode(newValue) }
    }

    public var attachments: [AttachmentRef] {
        get { CoreJSON.decode([AttachmentRef].self, from: attachmentsJSON, default: []) }
        set { attachmentsJSON = CoreJSON.encode(newValue) }
    }

    public var evidence: [OfferEvidence] {
        get { CoreJSON.decode([OfferEvidence].self, from: evidenceJSON, default: []) }
        set { evidenceJSON = CoreJSON.encode(newValue) }
    }

    public var splitFromIds: [String] {
        get { CoreJSON.decode([String].self, from: splitFromIdsJSON, default: []) }
        set { splitFromIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var splitFromSourceIds: [String] {
        get { CoreJSON.decode([String].self, from: splitFromSourceIdsJSON, default: []) }
        set { splitFromSourceIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var sourceIds: [String] {
        get { CoreJSON.decode([String].self, from: sourceIdsJSON, default: []) }
        set { sourceIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var userFieldTimestamps: [String: String] {
        get { CoreJSON.decode([String: String].self, from: userFieldTsJSON, default: [:]) }
        set { userFieldTsJSON = CoreJSON.encode(newValue) }
    }

    public func isFieldProtected(_ fieldKey: String) -> Bool {
        userFieldTimestamps[fieldKey] != nil
    }

    // MARK: - Canonical Tracking Clocks (Stored in Synced `user_field_ts_json`)

    enum CampaignTrackingState: Equatable {
        case explicitlyStopped(at: String)
        case explicitlyTracked(since: String)
        case automaticallyTracked(at: String)
        case untracked

        var isExplicitlyStopped: Bool {
            if case .explicitlyStopped = self { return true }
            return false
        }

        var explicitJoin: String? {
            if case .explicitlyTracked(let since) = self { return since }
            return nil
        }

        var isTracked: Bool {
            switch self {
            case .explicitlyTracked, .automaticallyTracked: return true
            case .explicitlyStopped, .untracked: return false
            }
        }
    }

    static let trackingJoinedTSKey = "tracking_joined_at"
    static let trackingStoppedTSKey = "tracking_stopped_at"
    static let autoTrackedTSKey = "auto_tracked_at"
    static let autoTrackClearedTSKey = "auto_track_cleared_at"

    /// Current meaning of `userFieldTimestamps["tracked_at"]`: explicit user tracking decision
    /// (explicit join when `trackedAt != nil`, explicit stop when `trackedAt == nil`, including
    /// resolutions written by `OfferRepository.mergeOffers`). Automatic tracking and its undo
    /// never write `"tracked_at"`.
    var effectiveTrackingJoinedAt: String? {
        let ts = userFieldTimestamps
        let explicitJoin = trackedAt != nil ? ts["tracked_at"] : nil
        return FieldClock.latest(ts[Self.trackingJoinedTSKey], explicitJoin)
    }

    var effectiveTrackingStoppedAt: String? {
        let ts = userFieldTimestamps
        let explicitStop = trackedAt == nil ? ts["tracked_at"] : nil
        return FieldClock.latest(ts[Self.trackingStoppedTSKey], explicitStop)
    }

    var effectiveAutoTrackedAt: String? {
        let ts = userFieldTimestamps
        if let autoAt = ts[Self.autoTrackedTSKey] { return autoAt }
        if effectiveTrackingJoinedAt == nil, effectiveTrackingStoppedAt == nil {
            return trackedAt
        }
        return nil
    }

    var autoTrackClearedAt: String? {
        userFieldTimestamps[Self.autoTrackClearedTSKey]
    }

    /// Single canonical decision for a campaign's tracking intent from its four monotonic clocks.
    /// Ties between explicit stop and explicit join resolve to stop; automatic tracking never
    /// overrides an explicit stop.
    static func resolveCampaignTrackingState(
        joinedAt: String?,
        stoppedAt: String?,
        autoTrackedAt: String?,
        autoTrackClearedAt: String?
    ) -> CampaignTrackingState {
        if let stoppedAt, joinedAt == nil || FieldClock.key(stoppedAt) >= FieldClock.key(joinedAt) {
            return .explicitlyStopped(at: stoppedAt)
        }
        if let joinedAt {
            return .explicitlyTracked(since: joinedAt)
        }
        if let autoTrackedAt,
           autoTrackClearedAt == nil || FieldClock.key(autoTrackedAt) > FieldClock.key(autoTrackClearedAt) {
            return .automaticallyTracked(at: autoTrackedAt)
        }
        return .untracked
    }

    var campaignTrackingState: CampaignTrackingState {
        Self.resolveCampaignTrackingState(
            joinedAt: effectiveTrackingJoinedAt,
            stoppedAt: effectiveTrackingStoppedAt,
            autoTrackedAt: effectiveAutoTrackedAt,
            autoTrackClearedAt: autoTrackClearedAt
        )
    }

    /// Derives `trackedAt` and `userFieldTimestamps["tracked_at"]` purely from the four
    /// monotonic tracking clocks via `resolveCampaignTrackingState`.
    mutating func applyCanonicalTrackingState(
        joinedAt: String?,
        stoppedAt: String?,
        autoTrackedAt: String?,
        autoTrackClearedAt: String?
    ) {
        var ts = userFieldTimestamps
        ts[Self.trackingJoinedTSKey] = joinedAt
        ts[Self.trackingStoppedTSKey] = stoppedAt
        ts[Self.autoTrackedTSKey] = autoTrackedAt
        ts[Self.autoTrackClearedTSKey] = autoTrackClearedAt

        switch Self.resolveCampaignTrackingState(
            joinedAt: joinedAt,
            stoppedAt: stoppedAt,
            autoTrackedAt: autoTrackedAt,
            autoTrackClearedAt: autoTrackClearedAt
        ) {
        case .explicitlyStopped(let at):
            trackedAt = nil
            ts["tracked_at"] = at
        case .explicitlyTracked(let since):
            trackedAt = since
            ts["tracked_at"] = since
        case .automaticallyTracked(let at):
            trackedAt = at
            ts.removeValue(forKey: "tracked_at")
        case .untracked:
            trackedAt = nil
            ts.removeValue(forKey: "tracked_at")
        }
        userFieldTimestamps = ts
    }

    /// Clears automatic tracking monotonically without marking the campaign explicitly stopped.
    mutating func clearAutomaticTracking(now: String) {
        let clearTS = FieldClock.next(
            now,
            after: FieldClock.latest(effectiveAutoTrackedAt, autoTrackClearedAt)
        )
        applyCanonicalTrackingState(
            joinedAt: effectiveTrackingJoinedAt,
            stoppedAt: effectiveTrackingStoppedAt,
            autoTrackedAt: effectiveAutoTrackedAt,
            autoTrackClearedAt: clearTS
        )
    }

    /// Applies the canonical merged tracking intent of `self` and `absorbed` using `campaignTrackingState`.
    mutating func applyMergedTracking(
        from absorbed: OfferRecord,
        keepTargetOnConflict: Bool?,
        latestParticipationClock: String?,
        now: String
    ) {
        let aState = campaignTrackingState, bState = absorbed.campaignTrackingState
        let conflict = (aState.isExplicitlyStopped && bState.isTracked)
            || (bState.isExplicitlyStopped && aState.isTracked)
        let targetStopped = effectiveTrackingStoppedAt
        let targetJoined = effectiveTrackingJoinedAt
        let autoAt = FieldClock.latest(effectiveAutoTrackedAt, absorbed.effectiveAutoTrackedAt)
        let autoCleared = FieldClock.latest(autoTrackClearedAt, absorbed.autoTrackClearedAt)
        let latestClock = [
            targetStopped, absorbed.effectiveTrackingStoppedAt,
            targetJoined, absorbed.effectiveTrackingJoinedAt,
            userFieldTimestamps["tracked_at"], absorbed.userFieldTimestamps["tracked_at"],
            latestParticipationClock,
        ].compactMap { $0 }.reduce(nil as String?, FieldClock.latest)

        let desiredStopped = conflict
            ? (keepTargetOnConflict == true ? aState.isExplicitlyStopped : bState.isExplicitlyStopped)
            : (aState.isExplicitlyStopped || bState.isExplicitlyStopped)
        let desiredExplicit = conflict
            ? !desiredStopped
            : (targetJoined != nil || absorbed.effectiveTrackingJoinedAt != nil)

        if desiredStopped {
            let stopTS = FieldClock.next(now, after: latestClock)
            applyCanonicalTrackingState(joinedAt: targetJoined, stoppedAt: stopTS, autoTrackedAt: autoAt, autoTrackClearedAt: autoCleared)
        } else if desiredExplicit {
            let existingValidJoin: String? = {
                if let a = targetJoined, targetStopped == nil || FieldClock.key(a) > FieldClock.key(targetStopped) { return a }
                if !conflict, let b = absorbed.effectiveTrackingJoinedAt, targetStopped == nil || FieldClock.key(b) > FieldClock.key(targetStopped) { return b }
                return nil
            }()
            let joinTS = existingValidJoin ?? FieldClock.next(now, after: latestClock)
            applyCanonicalTrackingState(joinedAt: joinTS, stoppedAt: targetStopped, autoTrackedAt: autoAt, autoTrackClearedAt: autoCleared)
        } else if aState.isTracked || bState.isTracked {
            let cleared = autoTrackClearedAt
            let baseAuto = autoAt ?? now
            let nextAuto = (cleared != nil && FieldClock.key(baseAuto) <= FieldClock.key(cleared))
                ? FieldClock.next(now, after: cleared) : baseAuto
            applyCanonicalTrackingState(joinedAt: nil, stoppedAt: nil, autoTrackedAt: nextAuto, autoTrackClearedAt: cleared)
        } else {
            applyCanonicalTrackingState(joinedAt: nil, stoppedAt: nil, autoTrackedAt: effectiveAutoTrackedAt, autoTrackClearedAt: autoTrackClearedAt)
        }
    }

    /// Reconciles tracking intent across remaining and split-off offers so attributable automatic
    /// tracking moves cleanly without fabricating explicit user locks or leaving orphans.
    static func applySplitTrackingState(
        remaining: inout OfferRecord,
        splitOff: inout OfferRecord,
        stayingParts: [ParticipationRecord],
        movingParts: [ParticipationRecord],
        now: String
    ) {
        let activeMoving = movingParts.filter(\.trackingEnabled)
        if let splitJoinedAt = FieldClock.earliest(activeMoving.compactMap { $0.userFieldTimestamps["explicit_join"] }) {
            splitOff.applyCanonicalTrackingState(joinedAt: splitJoinedAt, stoppedAt: nil, autoTrackedAt: nil, autoTrackClearedAt: nil)
        } else if !activeMoving.isEmpty {
            let autoAt = activeMoving
                .compactMap { $0.userFieldTimestamps["auto_tracked_at"] ?? $0.userFieldTimestamps["tracking_enabled"] }
                .reduce(nil as String?, FieldClock.latest)
                ?? remaining.effectiveAutoTrackedAt ?? remaining.trackedAt ?? now
            splitOff.applyCanonicalTrackingState(joinedAt: nil, stoppedAt: nil, autoTrackedAt: autoAt, autoTrackClearedAt: nil)
        } else {
            splitOff.applyCanonicalTrackingState(joinedAt: nil, stoppedAt: nil, autoTrackedAt: nil, autoTrackClearedAt: nil)
        }
        if case .automaticallyTracked = remaining.campaignTrackingState,
           !stayingParts.contains(where: \.trackingEnabled) {
            remaining.clearAutomaticTracking(now: now)
        }
    }
}

extension OfferRecord {
    /// Only current values can confer support. A source losing a field cannot later
    /// remove the replacement value when split from the campaign.
    var evidenceFields: [String: String] {
        let values: [String: String?] = [
            "issuer": IssuerRegistry.canonicalKey(for: issuer), "title": title, "benefit": benefit,
            "category": category.rawValue, "audience": audience == .unknown ? nil : audience.rawValue,
            "cadence": cadence, "deadline": deadline, "path": path, "fit_json": fitJSON,
            "provider_keys_json": providerKeys.isEmpty ? nil : providerKeysJSON
        ]
        return values.compactMapValues { value in
            value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
        }
    }

    /// Shared by editing, absorption and peer merge. Filter individual branches even
    /// when the combined eligibility predicate differs from the source predicate.
    func supportedEvidence(from source: OfferRecord, promote: Bool = true) -> [OfferEvidence] {
        let evidence = source.evidence
        guard promote else { return evidence.map { $0.withSupport(fields: []) } }
        guard evidence.contains(where: { $0.supportedFields != nil }) else { return evidence }
        let current = evidenceFields, original = source.evidenceFields
        let supported = Set(current.keys.filter { current[$0] == original[$0] })
        let providers = Set(providerKeys), clauses = fitPredicate?.clauses ?? []
        return evidence.map { item in
            guard let fields = item.supportedFields else { return item }
            return item.withSupport(fields: fields.filter(supported.contains),
                providers: item.supportedProviders?.filter(providers.contains),
                fitClauses: item.supportedFitClauses?.filter(clauses.contains))
        }
    }
}
