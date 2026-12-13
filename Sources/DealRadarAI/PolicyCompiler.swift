import Foundation

/// Target model tier for compiled policy clauses.
public enum PolicyPromptTier: String, Codable, CaseIterable, Sendable {
    /// Compact clauses optimized for Apple On-Device 3B & Stage-1 Triage.
    case compact = "compact"
    /// Full clauses for Cloud / Local 35B Stage-2 extraction & StateRouter.
    case full = "full"
}

/// Single declarative policy boundary in `PolicyCompiler.registry`, compiling Stage-1 Triage,
/// Stage-2 Extraction, and `StateRouter` instructions from one single source of truth.
public struct PolicyRule: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let intent: CanonicalMessageIntent
    public let compactClause: String
    public let fullClause: String
    public let minTier: PolicyPromptTier
    /// Expected fixture tags or `messageType` coverage labels verified by `DealRadarEval validate`.
    public let coverageIntents: [CanonicalMessageIntent]

    public init(
        id: String,
        intent: CanonicalMessageIntent,
        compactClause: String,
        fullClause: String,
        minTier: PolicyPromptTier = .compact,
        coverageIntents: [CanonicalMessageIntent]? = nil
    ) {
        self.id = id
        self.intent = intent
        self.compactClause = compactClause
        self.fullClause = fullClause
        self.minTier = minTier
        self.coverageIntents = coverageIntents ?? [intent]
    }
}

/// Coverage report returned by `PolicyCompiler.auditCoverage(...)` for `DealRadarEval validate`.
public struct PolicyCoverageAudit: Equatable, Sendable {
    public let totalRules: Int
    public let coveredRuleIDs: [String]
    public let uncoveredRuleIDs: [String]

    public var isComplete: Bool {
        uncoveredRuleIDs.isEmpty && totalRules > 0
    }
}

/// Declarative single-source policy compiler replacing hand-duplicated clauses across
/// Stage-1 Triage, `StateRouter`, and Stage-2 Extraction prompts.
public enum PolicyCompiler {
    /// Canonical ordered registry of all DealRadar offer inclusion & exclusion boundaries.
    public static let registry: [PolicyRule] = [
        PolicyRule(
            id: "policy.actionable_reward_direct",
            intent: .actionableDeal,
            compactClause: "直接领券、单笔消费/充值/还款即时立减/随机减、明确兑换码/口令、或里程/券到期提醒 → actionable_deal (reward)",
            fullClause: "【即享奖励/直减】直接点击领券、凭兑换码/口令兑换、里程或券到期提醒、以及无需报名累计的单笔消费/充值/还款满减、随机立减或直接返现，均为 actionable_deal（offerKind=reward）。"
        ),
        PolicyRule(
            id: "policy.actionable_campaign_task",
            intent: .actionableDeal,
            compactClause: "需报名/累计消费满X元或满X笔/多档阶梯/乘机满X次/周期循环刷卡/消费达标抽奖 → actionable_deal (campaign)",
            fullClause: "【达标/周期活动】需报名或受邀、累计消费满X元/满X笔、多档阶梯、乘机满X次/航段、刷卡累计里程、每日/每周/每月循环达标、资产提升或消费满额抽奖任务，均为 actionable_deal（offerKind=campaign）。"
        ),
        PolicyRule(
            id: "policy.actionable_completion_manual_claim",
            intent: .actionableDeal,
            compactClause: "活动达标后发来兑换码/券码或限时主动登录领取奖励 → actionable_deal (reward, isCompletionNotice=true)",
            fullClause: "【达标待领奖励】宣布活动已达标/奖励已解锁并附带兑换码、券码或提醒在截止日前主动登录 App 领取/兑换的通知，必须判为 actionable_deal（isCompletionNotice=true），绝不能归为 auto_credited_notice。"
        ),
        PolicyRule(
            id: "policy.reject_card_or_limit_ad",
            intent: .cardOrLimitAd,
            compactClause: "办新卡/新户首刷/升级白金卡/提额/分期/消费贷/借款放款推广 → card_or_limit_ad (拒绝)",
            fullClause: "【办卡/提额/分期推广】邀请申办新卡、新户首刷礼、升级白金/高端卡、临时/固定提额、账单分期手续费优惠、信用贷/惠农分期放款等，均判 card_or_limit_ad（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_enrollment_receipt",
            intent: .enrollmentReceipt,
            compactClause: "单纯「您已成功报名某活动」的确认回执（无新优惠细则） → enrollment_receipt (拒绝)",
            fullClause: "【报名成功回执】仅通知用户已成功报名、已开通或已参与某项活动且不含新奖励或领券入口的确认短信，判 enrollment_receipt（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_auto_credited_notice",
            intent: .autoCreditedNotice,
            compactClause: "返现/刷卡金/积分/里程已自动入账且无需主动领取、或群友晒单已到账 → auto_credited_notice (拒绝)",
            fullClause: "【已自动入账通知】明确写明刷卡金、返现、积分或里程已自动入账/已发放至账户且无需用户再操作，或群聊晒单「已到账/已领取」，判 auto_credited_notice（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_insurance_or_wealth",
            intent: .insuranceOrWealth,
            compactClause: "保险/理财/基金/存款/养老金/股票开户推销 → insurance_or_wealth (拒绝)",
            fullClause: "【保险理财推销】推销保险产品、银行理财、基金定投、大额存单、个人养老金开户或证券交易活动，判 insurance_or_wealth（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_routine_points_and_noise",
            intent: .otherNoise,
            compactClause: "普通消费扣款/余额账单/验证码、常规自有积分抵现或商城换购、运营商流量、非目标品牌促销、灰产收单/助力水贴 → other_noise (拒绝)",
            fullClause: "【噪音与常规扣分】普通刷卡消费/入账/余额/账单/还款提醒、验证码、无净增量补贴的常规积分抵现或商城兑换、运营商流量推广、普通零售/电商促销、POS收单广告及灰产收券/好友助力水贴，判 other_noise（isDeal=false）。"
        )
    ]

    /// Compiles compact Stage-1 Triage boundary lines from the declarative registry.
    public static func compileTriageClauses() -> String {
        registry.map { "- \($0.compactClause)" }.joined(separator: "\n")
    }

    /// Compiles StateRouter positive & negative classification clauses from the declarative registry.
    public static func compileRouterClauses(tier: PolicyPromptTier = .compact) -> String {
        registry.map { rule in
            let text = (tier == .compact) ? rule.compactClause : rule.fullClause
            return "- [\(rule.id)] \(text)"
        }.joined(separator: "\n")
    }

    /// Compiles full Stage-2 Extraction policy clauses from the declarative registry.
    public static func compileExtractionClauses(tier: PolicyPromptTier = .full) -> String {
        registry.map { rule in
            let text = (tier == .compact) ? rule.compactClause : rule.fullClause
            return "- \(text)"
        }.joined(separator: "\n")
    }

    /// Audits that every `PolicyRule` in `registry` is exercised by at least one fixture intent & expected polarity.
    public static func auditCoverage(
        observedIntents: Set<CanonicalMessageIntent>,
        hasActionableReward: Bool,
        hasActionableCampaign: Bool,
        hasCompletionManualClaim: Bool
    ) -> PolicyCoverageAudit {
        var covered: [String] = []
        var uncovered: [String] = []

        for rule in registry {
            let isHit: Bool = switch rule.id {
            case "policy.actionable_reward_direct":
                hasActionableReward && observedIntents.contains(.actionableDeal)
            case "policy.actionable_campaign_task":
                hasActionableCampaign && observedIntents.contains(.actionableDeal)
            case "policy.actionable_completion_manual_claim":
                hasCompletionManualClaim && observedIntents.contains(.actionableDeal)
            default:
                rule.coverageIntents.allSatisfy { observedIntents.contains($0) }
            }
            if isHit {
                covered.append(rule.id)
            } else {
                uncovered.append(rule.id)
            }
        }

        return PolicyCoverageAudit(
            totalRules: registry.count,
            coveredRuleIDs: covered,
            uncoveredRuleIDs: uncovered
        )
    }
}
