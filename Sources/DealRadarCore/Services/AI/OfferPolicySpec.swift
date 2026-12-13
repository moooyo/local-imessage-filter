import Foundation

/// Single canonical intent taxonomy shared across on-device Apple FoundationModels, Apple PCC, and Cloud/LAN APIs.
public enum CanonicalMessageIntent: String, Codable, CaseIterable, Sendable {
    case actionableDeal = "actionable_deal"
    case cardOrLimitAd = "card_or_limit_ad"
    case enrollmentReceipt = "enrollment_receipt"
    case autoCreditedNotice = "auto_credited_notice"
    case insuranceOrWealth = "insurance_or_wealth"
    case otherNoise = "other_noise"

    public var isActionable: Bool {
        self == .actionableDeal
    }

    public static func fromCloudMessageType(_ raw: String?) -> CanonicalMessageIntent? {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
        case "actionable_deal": return .actionableDeal
        case "card_or_limit_ad", "card_apply_ad": return .cardOrLimitAd
        case "enrollment_receipt": return .enrollmentReceipt
        case "auto_credited_notice": return .autoCreditedNotice
        case "insurance_or_wealth": return .insuranceOrWealth
        case "other_noise": return .otherNoise
        default: return nil
        }
    }
}

/// Single source of truth for DealRadar's AI classification, attribution, extraction, splitting,
/// and gray-zone deduplication policies. Both on-device Apple FM and Cloud/LAN backends derive
/// their instructions from this specification so rules never drift across providers.
public enum OfferPolicySpec {

    // MARK: - Domain Labels

    public static func enabledDomainLabels(for settings: AppSettings, compact: Bool = false) -> String {
        if compact {
            return settings.enabledDomains.map { domain -> String in
                switch domain {
                case .bank: "商业银行(bank)"
                case .cardNetwork: "卡组织(cardNetwork: 运通/Visa/万事达/JCB/银联)"
                case .payment: "支付平台(payment: 微信支付/支付宝/AlipayHK/云闪付/抖音支付/京东支付/美团支付/Apple Pay)"
                case .airline: "航空公司(airline)"
                }
            }.joined(separator: "、")
        }
        return settings.enabledDomains.map { domain -> String in
            switch domain {
            case .bank: "各大商业银行（招行/建行/工行/中行/农行/交行/中信/平安/广发/浦发/兴业/光大/民生/邮储/汇丰等，分行归并至总行名如“中国农业银行”）"
            case .cardNetwork: "卡组织（美国运通/Visa/万事达/JCB/中国银联官方直接发起的活动与礼遇）"
            case .payment: "各类支付渠道（微信支付、支付宝、抖音支付、云闪付、京东支付、美团支付、Apple Pay、华为支付、数字人民币等所有支付平台）"
            case .airline: "各大航空公司（国航/南航/东航/海航/厦航/深航/川航/国泰/全日空等）"
            }
        }.joined(separator: "；")
    }

    // MARK: - Shared Canonical Policy Clauses

    public static let timeConversionClause = """
    【时间换算规则】参考基准时间。仅当原文明确出现活动截止日期、月份（如“8月查看账单”“12月消费满100”“(12月)”“本月”“月底”均取该月最后一天 23:59）、日期区间（如“9月20日-10月31日”“8-12月”“有效期为09月”均取区间结束日）或相对有效期（如“今晚”取基准日当天 23:59，“明天”“本周末”按基准日换算）时，才换算填写 startTime / expireTime；注意手机顶部状态栏时间（如 20:47）或消息发布时间（如 2026/12/10 20:10）不是活动截止时间，未写明截止日期时 expireTime 必须返回空字符串，严禁填入基准时间或自行编造月底。
    """

    public static let attributionClause = """
    【出资机构归属原则（极重要）】归属永远看「真正出资发优惠的平台/机构」，地方分行统一归并至总行（如“深圳农行”填“中国农业银行”）：① 银行或卡组织出资的交通卡充值（八达通/西瓜卡/Suica/上海交通卡）或经支付宝/微信支付/云闪付/京东支付/Apple Pay 消费或发放的立减金、刷卡金、排名赛、资产提升/升金有礼，必须归属出资银行/卡组织，严禁归到交通卡、支付平台或微信群名；② 微信转发小程序卡片或银行 App 截图底部的机构署名（如“中国农业银行”）才是真正发起方；③ 第三方权益商代发银行持卡人权益（如【龙腾出行】代发农行贵宾厅券码）归属出资银行；④ 仅当优惠由支付平台自身直接出资（如微信支付摇一摇/提现免费券、支付宝冬日摇摇乐、AlipayHK 旅行+、云闪付62会员）时归属支付平台，且 AlipayHK/Alipay+ 归“AlipayHK”，云闪付 App 活动归“云闪付(payment)”，中国银联官方活动归“中国银联(cardNetwork)”；⑤ 严禁输出占位符、微信群名、运营商（联通/移动/电信）或 POS 收单机构（星驿付/中付/银盛/拉卡拉）。
    """

    public static let offerKindClause = """
    【区分活动与奖励】核心判断标准是「是否需要追踪报名/累计/周期进度」：① 凡是需要先报名/受邀参与、累计消费满X元或满X笔、多档阶梯达标、乘机满X次/飞满X航段、刷卡累计满X里程/积分、每日/每周/每月周期循环刷卡达标、资产提升或消费排名，或消费满额后抽奖的任务，一律填 campaign；② 凡是已经达标/奖励已解锁待领奖（如“恭喜达标/已完成目标/奖励已解锁需登录 App 领取或凭码兑换”——这绝不是 auto_credited_notice！）、已有兑换码/口令、直接点击领券、里程/券到期提醒，以及无需报名/无需累计且无周期循环的单笔即时消费/充值/还款满减、随机立减、即减或单笔直接返现，一律填 reward。
    """

    public static let campaignTargetAndRecurrenceClause = """
    【活动周期与门槛单位】① 仅当原文明确长期多期循环（如“每月”“月月刷”“每周四”“每日”）时才填 monthly/weekly/daily；仅针对单个具体月份或当月（如“8月”“12月”“本月已达标次月可抽”）一律填 one_time。② 消费满X元填 cny，满X美元填 usd；复合笔数条件（如“满6笔且每笔满20元”）的进度单位是 count、targetValue 填笔数（6），不要填单笔金额（20）；乘机/飞行类（如“乘机满2次赠2000里程”）的进度单位是 count、targetValue 填次数（2），绝不要把奖励里程（2000）填成门槛！③ 未写明具体金额/笔数门槛时 progressUnit 填 checklist 且 targetValue 填 0。
    """

    public static let actionEntryClause = """
    【入口与码值规则】URL 链接只放进 links，不要重复放进 codesAndPassphrases；links 和 codesAndPassphrases 必须逐字来自原文或 OCR（含中文口令如「微信支付领10元立减金」与英文券码如「CCB-DEMO-2026」），原文未提供网址时 links 必须为空数组，严禁编造占位链接或把状态栏时间/银行英文 Logo（如 BANK OF CHINA）填进优惠码。
    """

    // MARK: - Focused Stage-2B Extraction Instructions (Apple On-Device AI)

    /// Concise, schema-specific extraction prompt for on-device Apple FM Stage-2B after Stage-2A has already
    /// verified `actionableDeal`, `issuerName`, `domain`, and `offerKind`. Eliminates ~1,800 chars of redundant
    /// negative-rejection rules so 3B focuses its 8K context budget purely on accurate structured field extraction.
    public static func buildOnDeviceStage2BInstructions(
        offerKind: OfferKind,
        lockedIssuer: String,
        lockedDomain: DealDomain,
        anchorDate: Date,
        userHint: String?
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        let kindRole: String = switch offerKind {
        case .campaign:
            """
            你正在提取一条已确认的【周期/达标活动（campaign）】的结构化字段。已锁定机构：\(lockedIssuer)（\(lockedDomain.displayName)）。
            重点准确提取：简洁标题（title）、利益摘要（benefitSummary）、参与条件（conditions）、活动周期（recurrence）、进度单位与目标数值（progressUnit / targetValue）、多档阶梯（tiersSummary）、达标奖励描述（rewardDescription，保留核心金额与奖品词）、发奖时间（payoutTiming）、起止时间、以及原文中逐字出现的 links 与 codesAndPassphrases。
            \(campaignTargetAndRecurrenceClause)
            """
        case .reward:
            """
            你正在提取一条已确认的【即享奖励/领券/达标领奖（reward）】的结构化字段。已锁定机构：\(lockedIssuer)（\(lockedDomain.displayName)）。
            重点准确提取：简洁标题（title）、利益摘要（benefitSummary）、使用条件（conditions）、是否为活动达标领奖通知（isCompletionNotice：仅当原文明确写「已达标/恭喜达标/奖励已解锁/完成任务领奖」时为 true，并把对应活动名填进 completedCampaignHint）、起止/截止时间、以及原文中逐字出现的 links 与 codesAndPassphrases。
            """
        }

        var lines: [String] = [
            kindRole,
            timeConversionClause,
            actionEntryClause,
            "若图片 OCR 存在明显形近错别字（如「市减券」「消贵」「还效」），输出标题和摘要时自动纠偏为正常中文。",
            "基准时间：\(formatter.string(from: anchorDate))。"
        ]
        if let hint = userHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("用户特别提示：\(hint)")
        }
        lines.append("全程使用简体中文输出。")
        return lines.joined(separator: "\n")
    }

    // MARK: - Balanced Gray-Zone Duplicate Judge Policy

    /// Balanced cross-channel deduplication instructions that preserve 0% false merges while lifting
    /// small-model (Apple 3B) recall on genuinely identical SMS vs. WeChat poster/card rewordings.
    public static let duplicateJudgeInstructions = """
    你是优惠活动去重裁判。请判断下面两条来自同一机构的记录是否描述【同一个优惠活动或同一份权益】：
    【判 true（同一活动，应合并）】
    - 两条记录属于同一机构，且核心优惠力度（返现/立减金额、消费门槛）与活动期次/有效月份本质一致。
    - 允许来源渠道与措辞不同：例如官方短信 vs 微信群口语简称（如「8月消费达标满2万返88」vs「招行8月刷2万送88刷卡金」）、小程序转发卡片 vs 活动海报、标题详略不同、或其中一条省略了截止日期。
    【判 false（不同活动，保留两条）】
    - 不同月份或期次（如 8月活动 vs 9月活动）。
    - 不同消费门槛档位或明显不同的核心利益（如满5000返20 vs 满20000返88、里程活动 vs 机票代金券、加油券 vs 餐饮券）。
    - 明确面向不同卡种（借记卡/储蓄卡 vs 信用卡）、不同限定地区（如上海专享 vs 深圳专享）、不同限定支付渠道、或携带不同独立券码。
    请基于以上两条标准客观判断，特征吻合时果断判 true，存在上述明确冲突时判 false。
    """

    // MARK: - Multi-Offer Split Policy

    public static let offerSplitInstructions = """
    请识别这份内容（或截图）中有几条彼此完全独立的银行/卡组织/支付平台/航司优惠活动。
    严格遵守：
    1. 若文本包含编号/项目列表（如 1./2./3.、①/②、- ）且每条对应不同机构或不同优惠福利（如「1. 中国银行... 2. 招商银行...」或「① 建设银行... ② 支付宝...」），必须逐条拆分为对应数量的独立对象（2 条优惠输出 2 个 card，3 条输出 3 个 card）！
    2. 同一张活动卡片/同一条优惠内部的细则、参与步骤、名额限制（如「♦提示：1.仅限主卡 2.每人限1次」「参与步骤：1.报名 2.消费满6笔 3.抽奖」「●名额限2.5万份」）或同一活动的多档消费阶梯（如满5000赠20、满20000赠88），绝对不要拆成多个活动，必须合并进同 1 个 card 的 details 字段！
    3. issuerName 填该条活动真正的发起机构（微信转发卡片底部图标旁的名字如「中国农业银行」才是发起机构，即使标题里提到「京东支付」也填「中国农业银行」）。
    4. 若原文包含该条活动对应的网址链接（https://...）、兑换码或口令（如「口令：xxx」「兑换码 xxx」），必须逐字原样保留在该 card 的 details 字段中，严禁省略、截断或改写。
    5. 绝对不要重复输出同一条活动；忽略手机状态栏时间、聊天时间和系统截屏提示。
    """
}
