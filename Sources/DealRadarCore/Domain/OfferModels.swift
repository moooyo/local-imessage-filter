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
    public internal(set) var supportedFields: [String]?
    public internal(set) var supportedFitClauses: [SingleCardClause]?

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
        self.supportedFitClauses = nil
    }

    func withSupport(
        fields: [String]?,
        fitClauses: [SingleCardClause]? = nil
    ) -> OfferEvidence {
        var copy = self
        copy.supportedFields = fields.map { Array(Set($0)).sorted() }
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
    /// Optional structured reward quantity earned at this tier (e.g., 1/2/3 points for CITIC 36+1 or CIB Xingqingnian).
    public let rewardQuantity: ScaledQuantity?

    public init(
        threshold: ScaledQuantity,
        reward: String,
        highestOnly: Bool = true,
        rewardQuantity: ScaledQuantity? = nil
    ) {
        self.threshold = threshold
        self.reward = reward
        self.highestOnly = highestOnly
        self.rewardQuantity = rewardQuantity
    }
}

public extension OfferPlanningRules {
    /// Computes the total structured reward quantity earned for a given spend progress value.
    /// - If matched reward-bearing tiers all have `highestOnly == false`, sums their quantities (additive tiers).
    /// - Otherwise returns the highest achieved tier's `rewardQuantity` (cumulative tiers such as ¥2k→1pt, ¥4k→2pt, ¥6k→3pt).
    func earnedRewardQuantity(for progress: ScaledQuantity) -> ScaledQuantity? {
        guard let tiers, !tiers.isEmpty else { return nil }
        let matched = tiers
            .filter { $0.threshold.unit == progress.unit && progress.minorUnits >= $0.threshold.minorUnits && $0.rewardQuantity != nil }
            .sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        guard !matched.isEmpty else { return nil }
        if matched.allSatisfy({ !$0.highestOnly }) {
            guard let firstUnit = matched.first?.rewardQuantity?.unit else { return nil }
            let sum = matched.reduce(Int64(0)) { acc, tier in
                guard let rq = tier.rewardQuantity, rq.unit == firstUnit else { return acc }
                return acc + rq.minorUnits
            }
            return sum > 0 ? ScaledQuantity(minorUnits: sum, unit: firstUnit) : nil
        }
        return matched.last?.rewardQuantity
    }

    /// Returns the next spend tier not yet reached by `progress`, ordered by ascending threshold.
    func nextUnachievedTier(for progress: ScaledQuantity?) -> SpendTier? {
        guard let tiers, !tiers.isEmpty else { return nil }
        let sorted = tiers.sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        guard let progress else { return sorted.first }
        return sorted.first { $0.threshold.unit == progress.unit && progress.minorUnits < $0.threshold.minorUnits }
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
    /// Whether matching bank spend/refund notices automatically append `.delta` progress snapshots
    /// for card-scoped spend tasks. Defaults to `true` when `nil`.
    public var autoTrackSpendProgress: Bool?
    /// Verified calendar-month spend periods, independent of signup frequency and marketing text.
    public var resetsSpendMonthly: Bool?

    public var isAutoSpendProgressEnabled: Bool {
        autoTrackSpendProgress ?? true
    }

    public init(
        enrollmentMode: EnrollmentMode? = nil,
        enrollmentCycle: EnrollmentCycle? = nil,
        enrollmentDeadline: String? = nil,
        additionalEnrollmentDeadlines: [String]? = nil,
        paymentChannel: String? = nil,
        validWeekdays: [Int]? = nil,
        periodQuota: PeriodQuota? = nil,
        dropSchedule: DropSchedule? = nil,
        tiers: [SpendTier]? = nil,
        autoTrackSpendProgress: Bool? = nil,
        resetsSpendMonthly: Bool? = nil
    ) {
        self.resetsSpendMonthly = resetsSpendMonthly
        self.enrollmentMode = enrollmentMode
        self.enrollmentCycle = enrollmentCycle
        self.enrollmentDeadline = enrollmentDeadline
        self.additionalEnrollmentDeadlines = additionalEnrollmentDeadlines
        self.paymentChannel = paymentChannel
        self.validWeekdays = validWeekdays
        self.periodQuota = periodQuota
        self.dropSchedule = dropSchedule
        self.tiers = tiers
        self.autoTrackSpendProgress = autoTrackSpendProgress
    }
}

// MARK: - Offer Field Change History (In-Place Material Change Annotations)

public struct OfferFieldChange: Codable, Hashable, Sendable {
    public let field: String
    public let previous: String
    public let current: String
    public let changedAt: String
    public let sourceId: String?

    public init(
        field: String,
        previous: String,
        current: String,
        changedAt: String,
        sourceId: String? = nil
    ) {
        self.field = field
        self.previous = previous
        self.current = current
        self.changedAt = changedAt
        self.sourceId = sourceId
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
    public var trackingState: CampaignTrackingState
    public var publishedAt: String
    public var deletedAt: String?

    public var createdAt: String
    public var userFieldTsJSON: String
    public var seriesKey: String?
    public var isManual: Bool
    public var changeHistoryJSON: String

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
        case trackingState = "tracking_state"
        case publishedAt = "published_at"
        case deletedAt = "deleted_at"
        case createdAt = "created_at"
        case userFieldTsJSON = "user_field_ts_json"
        case seriesKey = "series_key"
        case isManual = "is_manual"
        case changeHistoryJSON = "change_history_json"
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
        trackingState: CampaignTrackingState? = nil,
        publishedAt: String = ISO8601Timestamp.string(),
        deletedAt: String? = nil,
        createdAt: String = ISO8601Timestamp.string(),
        userFieldTs: [String: String] = [:],
        seriesKey: String? = nil,
        isManual: Bool = false,
        changeHistory: [OfferFieldChange] = []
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
        self.trackingState = trackingState ?? (trackedAt != nil ? .explicitTracked : .untracked)
        self.publishedAt = publishedAt
        self.deletedAt = deletedAt
        self.createdAt = createdAt
        self.userFieldTsJSON = CoreJSON.encode(userFieldTs)
        let trimmedSeries = seriesKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.seriesKey = (trimmedSeries?.isEmpty == false) ? trimmedSeries : nil
        self.isManual = isManual
        self.changeHistoryJSON = CoreJSON.encode(changeHistory)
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

    public var effectiveSeriesKey: String {
        if let raw = seriesKey?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        return "\(IssuerRegistry.canonicalKey(for: canonicalIssuer))::\(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    public var changeHistory: [OfferFieldChange] {
        get { CoreJSON.decode([OfferFieldChange].self, from: changeHistoryJSON, default: []) }
        set { changeHistoryJSON = CoreJSON.encode(newValue) }
    }

    mutating func appendFieldChange(
        field: String,
        previous: String?,
        current: String?,
        changedAt: String,
        sourceId: String?
    ) {
        guard let prev = previous?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty,
              let curr = current?.trimmingCharacters(in: .whitespacesAndNewlines), !curr.isEmpty,
              prev != curr else { return }
        var history = changeHistory
        let duplicate = history.contains {
            $0.field == field && $0.previous == prev && $0.current == curr && $0.sourceId == sourceId
        }
        guard !duplicate else { return }
        history.append(
            OfferFieldChange(
                field: field,
                previous: prev,
                current: curr,
                changedAt: changedAt,
                sourceId: sourceId
            )
        )
        changeHistory = history
    }

    mutating func mergeChangeHistory(from incoming: [OfferFieldChange]) {
        guard !incoming.isEmpty else { return }
        var history = changeHistory
        var changed = false
        for item in incoming {
            let duplicate = history.contains {
                $0.field == item.field
                    && $0.previous == item.previous
                    && $0.current == item.current
                    && $0.sourceId == item.sourceId
            }
            if !duplicate {
                history.append(item)
                changed = true
            }
        }
        if changed {
            changeHistory = history
        }
    }

    public func isFieldProtected(_ fieldKey: String) -> Bool {
        userFieldTimestamps[fieldKey] != nil
    }

    private static let cardApplyTitleMarkers: [String] = [
        "新客礼", "新户礼", "开卡礼", "首刷礼", "办卡礼", "申卡礼",
        "新开户", "新注册", "新户专享", "新客专享", "新客户专享",
    ]

    /// True when the offer targets new card applications, new account openings, or new member registrations,
    /// placing it into the dedicated 「开卡礼」 tab separate from regular cardholder promos.
    public var isCardApplyOrNewMember: Bool {
        if category == .cardApply || audience == .newCustomer {
            return true
        }
        return Self.cardApplyTitleMarkers.contains { title.contains($0) }
    }

    // MARK: - Campaign Tracking State (Explicit Local Enum)

    public enum CampaignTrackingState: String, Codable, Hashable, CaseIterable, Sendable {
        case untracked
        case autoTracked = "auto_tracked"
        case explicitTracked = "explicit_tracked"
        case explicitStopped = "explicit_stopped"

        public var isExplicitlyStopped: Bool { self == .explicitStopped }
        public var isExplicitlyTracked: Bool { self == .explicitTracked }
        public var isTracked: Bool { self == .explicitTracked || self == .autoTracked }
    }

    /// Clears automatic tracking without marking the campaign explicitly stopped.
    mutating func clearAutomaticTracking() {
        guard trackingState == .autoTracked else { return }
        trackingState = .untracked
        trackedAt = nil
    }

    /// Applies the merged tracking intent of `self` and `absorbed` inside `mergeOffers`.
    mutating func applyMergedTracking(
        from absorbed: OfferRecord,
        keepTargetOnConflict: Bool?,
        now: String
    ) {
        let a = trackingState, b = absorbed.trackingState
        let conflict = (a.isExplicitlyStopped && b.isTracked) || (b.isExplicitlyStopped && a.isTracked)
        let desiredStopped = conflict
            ? (keepTargetOnConflict == true ? a.isExplicitlyStopped : b.isExplicitlyStopped)
            : (a.isExplicitlyStopped || b.isExplicitlyStopped)

        if desiredStopped {
            trackingState = .explicitStopped
            trackedAt = nil
        } else if conflict {
            trackingState = .explicitTracked
            trackedAt = (keepTargetOnConflict == true ? trackedAt : absorbed.trackedAt) ?? now
        } else if a.isExplicitlyTracked || b.isExplicitlyTracked {
            trackingState = .explicitTracked
            trackedAt = (a.isExplicitlyTracked ? trackedAt : absorbed.trackedAt) ?? trackedAt ?? absorbed.trackedAt ?? now
        } else if a.isTracked || b.isTracked {
            trackingState = .autoTracked
            trackedAt = FieldClock.latest(trackedAt, absorbed.trackedAt) ?? now
        } else {
            trackingState = .untracked
            trackedAt = nil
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
        if activeMoving.contains(where: { $0.trackingSource == .explicit }) {
            splitOff.trackingState = .explicitTracked
            splitOff.trackedAt = remaining.trackedAt ?? now
        } else if !activeMoving.isEmpty {
            splitOff.trackingState = .autoTracked
            splitOff.trackedAt = remaining.trackedAt ?? now
        } else {
            splitOff.trackingState = .untracked
            splitOff.trackedAt = nil
        }
        if remaining.trackingState == .autoTracked,
           !stayingParts.contains(where: \.trackingEnabled) {
            remaining.clearAutomaticTracking()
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
        let clauses = fitPredicate?.clauses ?? []
        return evidence.map { item in
            guard let fields = item.supportedFields else { return item }
            return item.withSupport(fields: fields.filter(supported.contains),
                fitClauses: item.supportedFitClauses?.filter(clauses.contains))
        }
    }
}
