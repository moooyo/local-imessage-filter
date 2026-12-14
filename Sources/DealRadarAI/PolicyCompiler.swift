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
    /// Channels where this rule is compiled into prompts (defaults to all channels).
    public let applicableChannels: Set<ChannelProfile>
    /// Optional channel-specific compact wording replacing `compactClause` for cleaner per-channel prompts.
    public let channelCompactClauses: [ChannelProfile: String]
    /// Optional channel-specific full wording replacing `fullClause` for cleaner per-channel prompts.
    public let channelFullClauses: [ChannelProfile: String]
    /// Expected fixture tags or `messageType` coverage labels verified by `DealRadarEval validate`.
    public let coverageIntents: [CanonicalMessageIntent]

    public init(
        id: String,
        intent: CanonicalMessageIntent,
        compactClause: String,
        fullClause: String,
        minTier: PolicyPromptTier = .compact,
        applicableChannels: Set<ChannelProfile> = ChannelProfile.allProfiles,
        channelCompactClauses: [ChannelProfile: String] = [:],
        channelFullClauses: [ChannelProfile: String] = [:],
        coverageIntents: [CanonicalMessageIntent]? = nil
    ) {
        self.id = id
        self.intent = intent
        self.compactClause = compactClause
        self.fullClause = fullClause
        self.minTier = minTier
        self.applicableChannels = applicableChannels
        self.channelCompactClauses = channelCompactClauses
        self.channelFullClauses = channelFullClauses
        self.coverageIntents = coverageIntents ?? [intent]
    }

    public func resolvedClause(tier: PolicyPromptTier, channel: ChannelProfile) -> String {
        switch tier {
        case .compact:
            return channelCompactClauses[channel] ?? compactClause
        case .full:
            return channelFullClauses[channel] ?? fullClause
        }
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
            compactClause: "直接领券、单笔消费/充值/还款即时立减/随机减、明确兑换码/口令、高价值积分兑换年费减免/贵宾厅/房晚/机票、或里程/券到期提醒 → actionable_deal (reward)",
            fullClause: "【即享奖励/直减】直接点击领券、凭兑换码/口令兑换、高价值积分兑换核心权益（年费减免/贵宾厅/酒店房晚/机票）、里程或券到期提醒、以及无需报名累计的单笔消费/充值/还款满减、随机立减或直接返现，均为 actionable_deal（offerKind=reward）。"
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
            compactClause: "活动达标或奖励已解锁（含航司积分/里程/立减金/兑换码），需主动登录 App 领取或凭码兑换 → actionable_deal (reward, isCompletionNotice=true)",
            fullClause: "【达标待领奖励】宣布活动已达标/奖励已解锁（含航司积分、里程、刷卡金、立减金或兑换码）并提醒主动登录 App 领取或凭码兑换的通知，必须判为 actionable_deal（isCompletionNotice=true），绝不能归为 auto_credited_notice。"
        ),
        PolicyRule(
            id: "policy.reject_card_or_limit_ad",
            intent: .cardOrLimitAd,
            compactClause: "一切邀请办理新信用卡/新户首刷/升级白金卡（哪怕附赠首刷立减金/免年费/拉杆箱也一律拒绝）、固定或临时额度提升邀请、借贷/乐分易预授信、仅利息或手续费打折的分期/消费贷推广 → card_or_limit_ad (拒绝)",
            fullClause: "【办卡/提额/分期推广】邀请申办新卡、新户首刷礼、升级白金/高端卡（哪怕附赠办卡立减金/免年费/拉杆箱）、临时/固定额度提升邀请、账单分期手续费打折、信用贷/乐分易预授信/惠农分期放款等，均判 card_or_limit_ad（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_enrollment_receipt",
            intent: .enrollmentReceipt,
            compactClause: "单纯「您已成功报名/登记成功/无需重复报名」确认回执（无新优惠细则） → enrollment_receipt (拒绝)",
            fullClause: "【报名成功回执】仅通知用户已成功报名、已开通或已登记某项活动（含无需重复报名）且不含新奖励或领券入口的确认短信，判 enrollment_receipt（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_auto_credited_notice",
            intent: .autoCreditedNotice,
            compactClause: "返现/刷卡金/积分/里程已自动入账且无需主动领取、或群友晒单「已到账/已领取成功」 → auto_credited_notice (拒绝)",
            fullClause: "【已自动入账通知】明确写明刷卡金、返现、积分或里程已自动入账/已发放至账户且无需用户再操作，或群聊晒单「已到账/已领取成功」，判 auto_credited_notice（isDeal=false）。",
            channelCompactClauses: [
                .sms: "返现/刷卡金/积分/里程已自动入账且无需主动领取的通知 → auto_credited_notice (拒绝)",
                .wechatSubscription: "仅回顾活动已结束或奖励已自动入账无需操作的通知 → auto_credited_notice (拒绝)"
            ],
            channelFullClauses: [
                .sms: "【已自动入账通知】明确写明刷卡金、返现、积分或里程已自动入账/已发放至账户且无需用户再领取或操作的通知，判 auto_credited_notice（isDeal=false）。",
                .wechatSubscription: "【已自动入账/回顾通知】仅说明返现或积分已自动入账无需用户操作的通知，判 auto_credited_notice（isDeal=false）。"
            ]
        ),
        PolicyRule(
            id: "policy.reject_insurance_or_wealth",
            intent: .insuranceOrWealth,
            compactClause: "保险参保/投保/续保（惠民保/苏惠保/车险/意外险）/银行理财/基金/存款/股票开户推销 → insurance_or_wealth (拒绝)",
            fullClause: "【保险理财推销】推销各类保险参保/投保/续保（如惠民保/苏惠保/车险/意外险）、银行理财、基金申购/定投、大额存单或证券开户活动，判 insurance_or_wealth（isDeal=false）。"
        ),
        PolicyRule(
            id: "policy.reject_routine_points_and_noise",
            intent: .otherNoise,
            compactClause: "普通消费扣款/余额账单/验证码、常规自有积分抵现或商城换购、运营商流量、非目标品牌促销、灰产收单/助力水贴 → other_noise (拒绝)",
            fullClause: "【噪音与常规扣分】普通刷卡消费/入账/余额/账单/还款提醒、验证码、无净增量补贴的常规积分抵现或积分商城好礼/实物换购、运营商流量推广、普通零售/电商促销、POS收单广告及灰产收券/好友助力水贴，判 other_noise（isDeal=false）。",
            channelCompactClauses: [
                .sms: "普通消费扣款/余额账单/还款提醒/验证码/取件码、常规自有积分抵现或商城换购、运营商流量、无署名钓鱼短信及非目标品牌促销 → other_noise (拒绝)",
                .wechatSubscription: "付款成功/消费扣款/账单还款通知、纯品牌资讯软文、无净增量补贴的常规自有积分抵现或商城换购、以及非目标品牌促销 → other_noise (拒绝)"
            ],
            channelFullClauses: [
                .sms: "【短信噪音与常规扣分】普通刷卡消费/入账/余额/账单/还款/约定还款提醒、验证码、取件码、无净增量补贴的常规积分抵现或积分商城好礼/实物换购、运营商流量推广、无具体银行/航司署名的陌生积分清零短信及非目标品牌促销，判 other_noise（isDeal=false）。",
                .wechatSubscription: "【订阅号非优惠通知与常规扣分】微信支付或银行官方号推送的付款成功/消费扣款/已享立减交易凭证/账单还款通知、纯品牌动态与科普软文、无净增量补贴的常规积分抵现或积分商城好礼/实物换购、以及非目标品牌促销，判 other_noise（isDeal=false）。"
            ]
        )
    ]

    /// Strips trailing Stage-2 snake_case arrow suffixes (e.g. ` → card_or_limit_ad (拒绝)`) when compiling
    /// into Stage-1 Triage (`{"hits": [...]}`) or Apple 3B camelCase Stage-2A prompts so small models never
    /// see conflicting target enum names.
    private static func strippingStage2ArrowSuffix(_ clause: String) -> String {
        if let range = clause.range(of: " → ") {
            return String(clause[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return clause
    }

    /// Returns only the rules applicable to `channelProfile`.
    public static func rules(for channelProfile: ChannelProfile) -> [PolicyRule] {
        registry.filter { $0.applicableChannels.contains(channelProfile) }
    }

    /// Compiles compact Stage-1 Triage boundary lines grouped into explicit `true` (keep) and `false` (reject)
    /// blocks directly from `PolicyCompiler.registry`, tailored for `channelProfile`.
    public static func compileTriageClauses(for channelProfile: ChannelProfile = .manual) -> String {
        let scoped = rules(for: channelProfile)
        let keep = scoped
            .filter { $0.intent == .actionableDeal }
            .map { "- \(strippingStage2ArrowSuffix($0.resolvedClause(tier: .compact, channel: channelProfile)))" }
            .joined(separator: "\n")
        let reject = scoped
            .filter { $0.intent != .actionableDeal }
            .map { "- \(strippingStage2ArrowSuffix($0.resolvedClause(tier: .compact, channel: channelProfile)))" }
            .joined(separator: "\n")
        return """
        【判 true（保留）】
        \(keep)
        【仅明确排除（判 false）】
        \(reject)
        """
    }

    /// Compiles StateRouter positive & negative classification clauses from the declarative registry.
    public static func compileRouterClauses(
        tier: PolicyPromptTier = .compact,
        for channelProfile: ChannelProfile = .manual
    ) -> String {
        rules(for: channelProfile).map { rule in
            let text = rule.resolvedClause(tier: tier, channel: channelProfile)
            return "- [\(rule.id)] \(text)"
        }.joined(separator: "\n")
    }

    /// Compiles full Stage-2 Extraction policy clauses from the declarative registry for `channelProfile`.
    public static func compileExtractionClauses(
        tier: PolicyPromptTier = .full,
        for channelProfile: ChannelProfile = .manual
    ) -> String {
        rules(for: channelProfile).map { rule in
            let text = rule.resolvedClause(tier: tier, channel: channelProfile)
            return "- \(text)"
        }.joined(separator: "\n")
    }

    /// Compiles the 7-way `AFMMessageIntent` classification rules for Apple On-Device 3B directly from
    /// `PolicyCompiler.registry` tailored to `channelProfile` with zero redundant lines or conflicting snake_case labels.
    public static func compileIntentClassificationClauses(
        enabledLabels: String,
        channelProfile: ChannelProfile = .manual
    ) -> [String] {
        func clause(for id: String) -> String {
            let raw = registry.first(where: { $0.id == id })?.resolvedClause(tier: .compact, channel: channelProfile) ?? ""
            return strippingStage2ArrowSuffix(raw)
        }
        let noiseSuffix: String = switch channelProfile {
        case .sms:
            "（含无具体银行/航司官方署名的陌生积分兑换通知）。"
        case .wechatSubscription:
            "（含纯品牌科普资讯软文与常规积分商城兑换）。"
        case .wechatGroup, .manual:
            "（含微信群闲聊/提问/交易支付或还款晒单截图、无具体银行/航司署名的陌生积分兑换）。"
        }
        return [
            "1. actionableDeal：真实出资机构属于【\(enabledLabels)】（含港卡/虚拟银行，及龙腾出行/空港易行等代发银行贵宾厅，或正文明示银行App如掌上生活/工银e生活并给出券码/链接）：① \(clause(for: "policy.actionable_reward_direct"))；② \(clause(for: "policy.actionable_campaign_task"))；③ \(clause(for: "policy.actionable_completion_manual_claim"))（含个人养老金缴存立减金、0息免息叠加立减、积分加赠与官方券/里程到期提醒）。",
            "2. cardLimitOrPaidInstallment：\(clause(for: "policy.reject_card_or_limit_ad"))（上述一律归此类，绝不能归为 actionableDeal！）。",
            "3. enrollmentReceipt：\(clause(for: "policy.reject_enrollment_receipt"))。",
            "4. autoCreditedNotice：\(clause(for: "policy.reject_auto_credited_notice"))（注意：需凭码兑换或主动领取的达标通知属于 actionableDeal）。",
            "5. insuranceOrWealth：\(clause(for: "policy.reject_insurance_or_wealth"))。",
            "6. nonTargetBrandPromo：非四类目标机构的商品或服务促销，如电信运营商（中国电信/移动/联通）、POS收单机构（星驿付/中付/银盛/拉卡拉）、外卖餐饮（美团外卖）、零售药房与电商商城（京东买药/抖音商城）、酒店（希尔顿）、票务（淘票票）、铁路（12306）。只有明确写美团支付/京东支付/抖音支付才属支付平台。",
            "7. routinePointsOrAccountNoise：\(clause(for: "policy.reject_routine_points_and_noise"))\(noiseSuffix)"
        ]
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
