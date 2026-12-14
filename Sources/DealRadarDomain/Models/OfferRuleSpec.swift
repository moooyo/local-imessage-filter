import Foundation

/// Card type eligibility constraint (`credit` vs `debit`).
public enum CardKindConstraint: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case credit
    case debit
}

/// Canonical payment channel eligibility constraint.
public enum PaymentChannelKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case wechatPay = "wechat_pay"
    case alipay = "alipay"
    case unionPay = "union_pay"
    case applePay = "apple_pay"
    case jdPay = "jd_pay"
    case meituanPay = "meituan_pay"
    case crossBorder = "cross_border"
    case offlineScan = "offline_scan"
    case pos = "pos"
}

/// Billing-period and weekday eligibility constraints.
public struct TimeWindowConstraint: Codable, Equatable, Hashable, Sendable {
    /// Canonical normalized billing period key (`YYYY-MM`, e.g. `"2026-08"`).
    public var periodKey: String?
    /// All explicit normalized months (`YYYY-MM`) mentioned in the offer text.
    public var mentionedPeriods: Set<String>
    /// Restricted days of the week (`1` = Monday ... `7` = Sunday).
    public var weekdays: Set<Int>

    public init(
        periodKey: String? = nil,
        mentionedPeriods: Set<String> = [],
        weekdays: Set<Int> = []
    ) {
        self.periodKey = periodKey
        self.mentionedPeriods = mentionedPeriods
        self.weekdays = weekdays
    }

    public var isEmpty: Bool {
        periodKey == nil && mentionedPeriods.isEmpty && weekdays.isEmpty
    }
}

/// Atomic eligibility predicate inside a `ConditionNode` AST.
public enum ConditionPredicate: Codable, Equatable, Hashable, Sendable {
    case cardKind(CardKindConstraint)
    case cardTier(String)
    case paymentChannel(Set<PaymentChannelKind>)
    case merchant(String)
    /// Canonical `RegionExtractor` scope; omitted when `RegionExtractor.nationalScope`.
    case region(String)
    case timeWindow(TimeWindowConstraint)
    case requiresEnrollment(channel: String?)
    case firstTransactionOrNewBind
}

/// Composable boolean AST for offer eligibility rules.
public indirect enum ConditionNode: Codable, Equatable, Hashable, Sendable {
    case all([ConditionNode])
    case any([ConditionNode])
    case predicate(ConditionPredicate)

    public static let empty: ConditionNode = .all([])

    public var isEmpty: Bool {
        flattenedPredicates.isEmpty
    }

    public var flattenedPredicates: [ConditionPredicate] {
        switch self {
        case .all(let children), .any(let children):
            return children.flatMap(\.flattenedPredicates)
        case .predicate(let pred):
            return [pred]
        }
    }
}

/// Metric tracked by a `GoalClause`.
public enum GoalMetric: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case spend
    case txCount = "tx_count"
    case flightSegment = "flight_segment"
    case mileagePoints = "mileage_points"
}

/// Whether a `GoalClause` accumulates across multiple transactions or applies to a single transaction.
public enum GoalScope: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case cumulative
    case singleTx = "single_tx"
}

/// Canonical currency unit for spend goals and currency-compatibility guards.
public enum GoalCurrency: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case cny
    case usd
    case hkd
}

/// Structured spend/count/segment/mileage target tier for a campaign or conditional offer.
public struct GoalClause: Codable, Equatable, Hashable, Sendable {
    public var metric: GoalMetric
    public var scope: GoalScope
    public var threshold: Double
    public var currency: GoalCurrency?
    public var minPerTx: Double?
    public var rewardSummary: String?

    public init(
        metric: GoalMetric,
        scope: GoalScope = .cumulative,
        threshold: Double,
        currency: GoalCurrency? = nil,
        minPerTx: Double? = nil,
        rewardSummary: String? = nil
    ) {
        self.metric = metric
        self.scope = scope
        self.threshold = threshold
        self.currency = currency
        self.minPerTx = minPerTx
        self.rewardSummary = rewardSummary
    }
}

/// Instant checkout voucher tier for `.reward` offers (e.g. `满50减10`).
public struct VoucherTierSpec: Codable, Equatable, Hashable, Sendable {
    public var threshold: Double
    public var discount: Double

    public init(threshold: Double, discount: Double) {
        self.threshold = threshold
        self.discount = discount
    }
}

/// Participation or reward ceiling cap (e.g. `每人限参与1次`, `每月封顶50元`).
public struct CapConstraint: Codable, Equatable, Hashable, Sendable {
    public var limitCount: Int?
    public var maxRewardAmount: Double?
    public var periodLabel: String?

    public init(
        limitCount: Int? = nil,
        maxRewardAmount: Double? = nil,
        periodLabel: String? = nil
    ) {
        self.limitCount = limitCount
        self.maxRewardAmount = maxRewardAmount
        self.periodLabel = periodLabel
    }
}

/// Canonical incompatibility categories mapped 1:1 to `StateTransitionGuardStage` audit rule IDs.
public enum RuleIncompatibilityKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case regionConflict = "region_conflict"
    case cardKindConflict = "card_kind_conflict"
    case periodConflict = "period_conflict"
    case campaignTargetConflict = "campaign_target_conflict"
    case currencyUnitMismatch = "currency_unit_mismatch"
    case rewardVoucherTierConflict = "reward_voucher_tier_conflict"

    public var auditRuleID: String {
        switch self {
        case .regionConflict:
            return "state_guard.cross_region_conflict"
        case .cardKindConflict:
            return "state_guard.card_kind_conflict"
        case .periodConflict:
            return "state_guard.cross_period_conflict"
        case .campaignTargetConflict:
            return "state_guard.conflicting_campaign_target"
        case .currencyUnitMismatch:
            return "state_guard.currency_unit_mismatch"
        case .rewardVoucherTierConflict:
            return "state_guard.conflicting_reward_voucher_tier"
        }
    }
}

/// Concrete rule conflict detected when comparing an existing target `OfferRuleSpec` against an incoming offer.
public struct RuleIncompatibility: Codable, Equatable, Hashable, Sendable {
    public let kind: RuleIncompatibilityKind
    public let auditRuleID: String
    public let reason: String

    public init(kind: RuleIncompatibilityKind, reason: String) {
        self.kind = kind
        self.auditRuleID = kind.auditRuleID
        self.reason = reason
    }
}

/// Structured, deterministic condition AST representing an offer's eligibility, goals, voucher tiers, and caps.
public struct OfferRuleSpec: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var offerKind: OfferKind
    public var eligibility: ConditionNode
    public var goals: [GoalClause]
    public var voucherTiers: [VoucherTierSpec]
    public var caps: [CapConstraint]
    /// Explicit currencies observed in source text or fallback metadata so USD-vs-CNY checks work
    /// even when an incoming notification carries no structured `GoalClause`.
    public var mentionedCurrencies: Set<GoalCurrency>

    public init(
        schemaVersion: Int = OfferRuleSpec.currentSchemaVersion,
        offerKind: OfferKind,
        eligibility: ConditionNode = .empty,
        goals: [GoalClause] = [],
        voucherTiers: [VoucherTierSpec] = [],
        caps: [CapConstraint] = [],
        mentionedCurrencies: Set<GoalCurrency> = []
    ) {
        self.schemaVersion = schemaVersion
        self.offerKind = offerKind
        self.eligibility = eligibility
        self.goals = goals
        self.voucherTiers = voucherTiers
        self.caps = caps
        self.mentionedCurrencies = mentionedCurrencies
    }

    // MARK: - Derived AST Projections

    /// Canonical region scope (defaults to `RegionExtractor.nationalScope` when no `.region` predicate is present).
    public var regionScope: String {
        for pred in eligibility.flattenedPredicates {
            if case .region(let scope) = pred, !scope.isEmpty {
                return RegionExtractor.normalize(scope)
            }
        }
        return RegionExtractor.nationalScope
    }

    /// Unambiguous card kind constraint, or `nil` when omitted or both debit and credit appear.
    public var cardKind: CardKindConstraint? {
        var kinds: Set<CardKindConstraint> = []
        for pred in eligibility.flattenedPredicates {
            if case .cardKind(let kind) = pred {
                kinds.insert(kind)
            }
        }
        return kinds.count == 1 ? kinds.first : nil
    }

    /// Normalized `YYYY-MM` period key if the spec carries a single monthly billing period.
    public var normalizedPeriodKey: String? {
        for pred in eligibility.flattenedPredicates {
            if case .timeWindow(let tw) = pred,
               let normalized = Self.normalizeMonthlyPeriodKey(tw.periodKey) {
                return normalized
            }
        }
        return nil
    }

    /// All normalized `YYYY-MM` periods explicitly mentioned in this spec (falling back to `periodKey`
    /// only when `mentionedPeriods` is empty on a manually constructed spec).
    public var effectiveMentionedPeriods: Set<String> {
        var periods: Set<String> = []
        for pred in eligibility.flattenedPredicates {
            if case .timeWindow(let tw) = pred {
                if !tw.mentionedPeriods.isEmpty {
                    for p in tw.mentionedPeriods {
                        if let norm = Self.normalizeMonthlyPeriodKey(p) {
                            periods.insert(norm)
                        }
                    }
                } else if let norm = Self.normalizeMonthlyPeriodKey(tw.periodKey) {
                    periods.insert(norm)
                }
            }
        }
        return periods
    }

    /// Highest-threshold goal representing the top tier of the campaign (matching multi-tier max semantics).
    public var primaryGoal: GoalClause? {
        let valid = goals.filter { $0.threshold > 0 && $0.threshold.isFinite }
        guard !valid.isEmpty else { return nil }
        let cumulative = valid.filter { $0.scope == .cumulative }
        let pool = cumulative.isEmpty ? valid : cumulative
        return pool.max { $0.threshold < $1.threshold }
    }

    /// Union of explicitly mentioned currencies and currencies present on `goals`.
    public var effectiveCurrencies: Set<GoalCurrency> {
        var currencies = mentionedCurrencies
        for goal in goals {
            if let c = goal.currency {
                currencies.insert(c)
            }
        }
        return currencies
    }

    // MARK: - Conflict Detection

    /// Evaluates rule compatibility against an incoming offer spec in strict priority order:
    /// 1. Region conflict
    /// 2. Card kind conflict (`.debit` vs `.credit`)
    /// 3. When `self.offerKind == .campaign` (and `!incomingHasLiveProgressCue`):
    ///    a. Period conflict
    ///    b. Campaign target conflict (>25% delta on same metric & compatible currency)
    ///    c. Currency unit mismatch (USD target vs CNY-only incoming)
    /// 4. When `self.offerKind == .reward`:
    ///    a. Reward voucher tier conflict (no voucher pair within <=25% on both threshold and discount)
    public func firstConflict(
        with incoming: OfferRuleSpec,
        incomingHasLiveProgressCue: Bool = false
    ) -> RuleIncompatibility? {
        // 1. Region conflict
        let targetRegion = self.regionScope
        let incomingRegion = incoming.regionScope
        if targetRegion != RegionExtractor.nationalScope
            && incomingRegion != RegionExtractor.nationalScope
            && !RegionExtractor.regionsOverlap(targetRegion, incomingRegion) {
            return RuleIncompatibility(
                kind: .regionConflict,
                reason: "Incoming region \(incomingRegion) conflicts with target region \(targetRegion)"
            )
        }

        // 2. Card kind conflict
        if let targetKind = self.cardKind,
           let incomingKind = incoming.cardKind,
           targetKind != incomingKind {
            return RuleIncompatibility(
                kind: .cardKindConflict,
                reason: "Card kind mismatch: target=\(targetKind.rawValue) vs incoming=\(incomingKind.rawValue)"
            )
        }

        // 3. Campaign-specific guards
        if self.offerKind == .campaign {
            if !incomingHasLiveProgressCue {
                // 3a. Period conflict
                if let targetPeriod = self.normalizedPeriodKey {
                    let incomingPeriods = incoming.effectiveMentionedPeriods
                    if !incomingPeriods.isEmpty && !incomingPeriods.contains(targetPeriod) {
                        return RuleIncompatibility(
                            kind: .periodConflict,
                            reason: "Incoming period \(incomingPeriods.sorted().joined(separator: ",")) != target period \(targetPeriod)"
                        )
                    }
                }

                // 3b. Campaign target conflict
                if let targetGoal = self.primaryGoal,
                   let incomingGoal = incoming.primaryGoal,
                   targetGoal.metric == incomingGoal.metric,
                   Self.areCurrenciesCompatible(targetGoal.currency, incomingGoal.currency) {
                    let ratio = abs(incomingGoal.threshold - targetGoal.threshold) / max(targetGoal.threshold, incomingGoal.threshold)
                    if ratio > 0.25 {
                        return RuleIncompatibility(
                            kind: .campaignTargetConflict,
                            reason: "Campaign target differs by >25% (target=\(targetGoal.threshold) vs incoming=\(incomingGoal.threshold))"
                        )
                    }
                }

                // 3c. Currency unit mismatch (USD campaign vs CNY-only incoming)
                let targetIsUSD = (self.primaryGoal?.metric == .spend && self.primaryGoal?.currency == .usd)
                    || (self.goals.isEmpty && self.mentionedCurrencies.contains(.usd) && !self.mentionedCurrencies.contains(.cny))
                if targetIsUSD {
                    let incomingCurrencies = incoming.effectiveCurrencies
                    if incomingCurrencies.contains(.cny) && !incomingCurrencies.contains(.usd) {
                        return RuleIncompatibility(
                            kind: .currencyUnitMismatch,
                            reason: "Incoming CNY offer cannot merge into existing USD campaign"
                        )
                    }
                }
            }
        } else if self.offerKind == .reward {
            // 4. Reward instant-voucher tier conflict
            if !self.voucherTiers.isEmpty && !incoming.voucherTiers.isEmpty {
                let hasMatch = self.voucherTiers.contains { tp in
                    incoming.voucherTiers.contains { ip in
                        guard tp.threshold > 0, ip.threshold > 0, tp.discount > 0, ip.discount > 0 else {
                            return false
                        }
                        let thRatio = abs(tp.threshold - ip.threshold) / max(tp.threshold, ip.threshold)
                        let discRatio = abs(tp.discount - ip.discount) / max(tp.discount, ip.discount)
                        return thRatio <= 0.25 && discRatio <= 0.25
                    }
                }
                if !hasMatch, let t0 = self.voucherTiers.first, let i0 = incoming.voucherTiers.first {
                    return RuleIncompatibility(
                        kind: .rewardVoucherTierConflict,
                        reason: "Reward voucher tier mismatch: target=满\(t0.threshold)减\(t0.discount) vs incoming=满\(i0.threshold)减\(i0.discount)"
                    )
                }
            }
        }

        return nil
    }

    // MARK: - Helpers

    internal static func normalizeMonthlyPeriodKey(_ raw: String?) -> String? {
        guard let raw, raw.count == 7, raw.contains("-") else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]), (2000...2099).contains(year),
              let month = Int(parts[1]), (1...12).contains(month) else {
            return nil
        }
        return String(format: "%04d-%02d", year, month)
    }

    private static func areCurrenciesCompatible(_ lhs: GoalCurrency?, _ rhs: GoalCurrency?) -> Bool {
        if lhs == rhs { return true }
        // USD is strictly incompatible with CNY/HKD/nil (handled by `.currencyUnitMismatch`).
        if (lhs == .usd) != (rhs == .usd) { return false }
        // `ProgressUnit` stores HKD campaigns as `.cny`, so `.cny` and `.hkd` remain comparable.
        return true
    }
}
