import Foundation
import FoundationModels

public struct DealAnalysisInput: Sendable {
    public var sender: String
    public var text: String
    public var imageURLs: [URL]
    public var receivedAt: Date
    public var sourceKind: SourceKind
    public var sourceMessageID: String?
    public var userHint: String?
    public var feedbackExamples: [UserFeedbackExample]

    public init(
        sender: String,
        text: String,
        imageURLs: [URL] = [],
        receivedAt: Date = Date(),
        sourceKind: SourceKind = .messages,
        sourceMessageID: String? = nil,
        userHint: String? = nil,
        feedbackExamples: [UserFeedbackExample] = []
    ) {
        self.sender = sender
        self.text = text
        self.imageURLs = imageURLs
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.sourceMessageID = sourceMessageID
        self.userHint = userHint
        self.feedbackExamples = feedbackExamples
    }
}

public struct DealAnalysisResult: Sendable {
    public var isDeal: Bool
    public var offerKind: OfferKind
    public var campaignDetails: CampaignDetails?
    public var isCompletionNotice: Bool
    public var completedCampaignHint: String
    public var confidence: Double
    public var reason: String
    public var issuerName: String
    public var domain: DealDomain
    public var title: String
    public var benefitSummary: String
    public var conditions: [String]
    public var startTime: Date?
    public var expireTime: Date?
    public var rawTimeText: String
    public var actionEntries: [ActionEntry]
    public var needsReview: Bool
    public var ocrText: String
    public var providerName: String

    public init(
        isDeal: Bool,
        offerKind: OfferKind,
        campaignDetails: CampaignDetails? = nil,
        isCompletionNotice: Bool = false,
        completedCampaignHint: String = "",
        confidence: Double,
        reason: String,
        issuerName: String,
        domain: DealDomain,
        title: String,
        benefitSummary: String,
        conditions: [String] = [],
        startTime: Date? = nil,
        expireTime: Date? = nil,
        rawTimeText: String = "",
        actionEntries: [ActionEntry] = [],
        needsReview: Bool = false,
        ocrText: String = "",
        providerName: String = ""
    ) {
        self.isDeal = isDeal
        self.offerKind = offerKind
        self.campaignDetails = campaignDetails
        self.isCompletionNotice = isCompletionNotice
        self.completedCampaignHint = completedCampaignHint
        self.confidence = confidence
        self.reason = reason
        self.issuerName = issuerName
        self.domain = domain
        self.title = title
        self.benefitSummary = benefitSummary
        self.conditions = conditions
        self.startTime = startTime
        self.expireTime = expireTime
        self.rawTimeText = rawTimeText
        self.actionEntries = actionEntries
        self.needsReview = needsReview
        self.ocrText = ocrText
        self.providerName = providerName
    }
}

public struct ProgressUpdateResult: Sendable {
    public var currentValue: Double?
    public var targetValue: Double?
    public var isCompleted: Bool
    public var summaryNote: String
    public var ocrText: String
}

public enum AppleAIAvailabilityStatus: Equatable, Sendable {
    case available(modelName: String, supportsVision: Bool, contextSize: Int)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

// MARK: - Apple FoundationModels Generable Schemas

@Generable
struct AFMProgressExtraction {
    @Guide(description: "从截图或文本中解析出的当前已完成进度数值（金额或笔数，未明确出现数字时填 -1）")
    var currentValue: Double

    @Guide(description: "目标达标数值（金额或笔数，未明确出现时填 -1）")
    var targetValue: Double

    @Guide(description: "页面或文本是否明确显示该活动已经达标、已完成或已解锁奖励")
    var isCompleted: Bool

    @Guide(description: "一句话简述解析到的进度信息，如：当前已累计消费 ¥12,450 / ¥20,000")
    var summaryNote: String
}

@Generable
struct AFMTriageResult {
    @Guide(description: "是否为银行、卡组织(美国运通/Visa/万事达/JCB/银联)、各类支付平台(微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay等)、或航空公司发起的真实可赚取优惠、免息/返现或礼遇。验证码、取件码、普通动账提醒、仅打折仍需付利息的分期/贷款、保险理财广告一律为 false。")
    var isDeal: Bool
}

@Generable
struct AFMOfferCard {
    @Guide(description: "该张卡片或活动的真正发起机构（注意：微信转发卡片底部的署名如“中国农业银行”才是发起机构）")
    var issuerName: String

    @Guide(description: "该条活动的完整主标题（名额限制、单条规则说明绝对不要单独作为一条活动）")
    var title: String

    @Guide(description: "归属于该活动的所有补充细节、消费门槛、名额限制与时间说明（合并为一句，不要拆成多条）")
    var details: String
}

@Generable
struct AFMOfferSplit {
    @Guide(description: "只输出彼此完全独立的不同优惠活动列表（例如微信截图中有 2 张不同活动卡片则严格返回 2 条；单张海报只返回 1 条；同一活动的多条 bullet 规则必须合并在同一条的 details 内，绝不拆条、绝不重复）")
    var cards: [AFMOfferCard]
}

@Generable
struct AFMDenseTriageItem {
    @Guide(description: "局部序号 1..N")
    var id: Int

    @Guide(description: "是否为目标优惠活动或领奖通知")
    var isDeal: Bool
}

@Generable
struct AFMDenseBatchTriage {
    @Guide(description: "必须按顺序逐条输出本批每一条消息（1..N）的判定结果，不得遗漏任何序号")
    var items: [AFMDenseTriageItem]
}

@Generable
struct AFMDuplicateVerdict {
    @Guide(description: "这两条记录是否描述同一个机构发起的同一个优惠活动或同一份权益（允许短信与微信海报措辞不同，但不同月份期次、不同档位或不同券码必须为 false）")
    var isSameOffer: Bool
}

@Generable
struct AFMIntentAndKind {
    @Guide(description: "先思考消息意图，六选一：actionable_deal（银行/卡组织/支付平台/航司发起的真实优惠、返现、满减、免息或净赚返现分期、立减金券码、贵宾厅或积分里程礼遇）、card_or_limit_ad（办新卡、升级卡、提额、仅利息或手续费打折的分期/贷款）、enrollment_receipt（纯已报名回执）、auto_credited_notice（无需操作的自动入账通知）、insurance_or_wealth（保险/理财/基金推广）、other_noise（验证码、动账/账单提醒、常规积分抵现、钓鱼短信、或非目标机构商品广告）")
    var messageType: String

    @Guide(description: "一句话简述判定理由")
    var reason: String

    @Guide(description: "仅当 messageType 为 actionable_deal 时为 true，其余一律为 false")
    var isDeal: Bool

    @Guide(description: "判定置信度 0.0 到 1.0")
    var confidence: Double

    @Guide(description: "所属大类四选一：银行、卡组织、支付平台、航司；非目标优惠留空")
    var domain: String

    @Guide(description: "规范发起机构名（如招商银行、中国农业银行、美国运通、微信支付、中国国航）；非目标优惠留空")
    var issuerName: String

    @Guide(description: "二选一：需先累计消费满X元/满X笔/报名刷卡达标后才发奖填 campaign；已达标直接领券/凭码兑换/到期提醒/直接立减填 reward；非目标优惠留空")
    var offerKind: String
}

@Generable
struct AFMRewardExtraction {
    @Guide(description: "精炼奖励标题（突出立减/返现/券码或权益核心价值）")
    var title: String

    @Guide(description: "一句话核心优惠力度摘要")
    var benefitSummary: String

    @Guide(description: "门槛与使用限制条件列表，无则空数组")
    var conditions: [String]

    @Guide(description: "仅原文明确写出开始/开抢时间时填 YYYY-MM-DD HH:mm 或 YYYY-MM-DD；无则空字符串")
    var startTime: String

    @Guide(description: "仅原文明确写出截止日期、月份或相对有效期时填 YYYY-MM-DD HH:mm 或 YYYY-MM-DD；无则空字符串，严禁填基准时间")
    var expireTime: String

    @Guide(description: "原文时间描述片段，无则空字符串")
    var rawTimeText: String

    @Guide(description: "仅填原文纯优惠码、兑换码或口令（不填URL，不填银行英文Logo），无则空数组")
    var codesAndPassphrases: [String]

    @Guide(description: "原文或图片中出现的精确活动/领取 URL（严禁编造），无则空数组")
    var links: [String]

    @Guide(description: "若该消息宣布某项活动已达标并可领奖，填 true，否则 false")
    var isCompletionNotice: Bool

    @Guide(description: "isCompletionNotice 为 true 时填写达成的原活动简称，否则留空")
    var completedCampaignHint: String

    @Guide(description: "一句话简明领取/使用入口（不要分步编号，已有明确链接/券码可留空）")
    var participationGuide: String
}

@Generable
struct AFMCampaignExtraction {
    @Guide(description: "精炼活动标题（突出活动名与核心奖励）")
    var title: String

    @Guide(description: "一句话活动力度摘要")
    var benefitSummary: String

    @Guide(description: "参与门槛与限制条件列表，无则空数组")
    var conditions: [String]

    @Guide(description: "仅原文明确写出活动开始时间时填 YYYY-MM-DD HH:mm 或 YYYY-MM-DD；无则空字符串")
    var startTime: String

    @Guide(description: "仅原文明确写出截止日期、月份或日期区间时填结束日 YYYY-MM-DD HH:mm 或 YYYY-MM-DD；无则空字符串，严禁填基准时间")
    var expireTime: String

    @Guide(description: "原文时间描述片段，无则空字符串")
    var rawTimeText: String

    @Guide(description: "周期四选一：one_time（一次性/单月）、daily（每日）、weekly（每周）、monthly（每月/月月刷）")
    var recurrence: String

    @Guide(description: "周期补充说明（如每周三、每月限1次），无则留空")
    var recurrenceNote: String

    @Guide(description: "任务门槛单位五选一：cny（满X元人民币）、usd（满X美元）、count（满X笔/次）、points（累计X里程/积分）、checklist（无具体数值门槛）")
    var progressUnit: String

    @Guide(description: "需要消费达标的任务门槛数值（如满20000元填 20000，满3笔填 3）。严禁填入奖励金额；无数值门槛填 0")
    var targetValue: Double

    @Guide(description: "存在多档位时填“数值:奖励”数组（如 [\"5000:10元刷卡金\", \"20000:50元刷卡金\"]）；无则空数组")
    var tiersSummary: [String]

    @Guide(description: "达标后的奖励内容（如 50元刷卡金、800元机票券）")
    var rewardDescription: String

    @Guide(description: "奖励发放时间或领取规则（如 次月15日前入账），无则留空")
    var payoutTiming: String

    @Guide(description: "原文或图片中的精确报名/活动 URL（严禁编造），无则空数组")
    var links: [String]

    @Guide(description: "原文纯口令或优惠码（不填URL），无则空数组")
    var codesAndPassphrases: [String]

    @Guide(description: "一句话简明报名/参与路径（不要分步编号）")
    var participationGuide: String
}

@Generable
struct AFMDealExtraction {
    @Guide(description: "先思考消息意图，六选一：actionable_deal（银行/卡组织、各类支付平台、或航司发起的真实优惠/返现/满减/免息分期或净赚返现分期/立减金券码/贵宾厅或积分里程礼遇）、card_or_limit_ad（办新卡、升级白金卡、临时/固定额度提升邀请、仅利息或手续费打折但用户仍需付费的现金分期/账单分期/贷款备用金）、enrollment_receipt（纯“已成功报名/无需重复报名”回执）、auto_credited_notice（已触发返现并提示“预计X日内自动入账”）、insurance_or_wealth（保险如苏惠保/车险、理财、基金推广）、other_noise（验证码、普通消费/账单/还款通知、或非银行/卡组织/支付平台/航司的普通商品/运营商广告）")
    var messageType: String

    @Guide(description: "一句话简述判定理由")
    var reason: String

    @Guide(description: "仅当 messageType 为 actionable_deal 时为 true，其余一律为 false")
    var isDeal: Bool

    @Guide(description: "判定置信度 0.0 到 1.0")
    var confidence: Double

    @Guide(description: "所属大类，仅限四选一：银行（各大商业银行信用卡与借记卡）、卡组织（美国运通/Visa/万事达/JCB/中国银联官方活动）、支付平台（微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay/数字人民币等所有支付渠道）、航司；非目标优惠时返回空字符串")
    var domain: String

    @Guide(description: "规范的机构或卡组织名称，例如：招商银行、建设银行、中国银行、兴业银行、美国运通、微信支付、支付宝、抖音支付、云闪付、京东支付、中国国航；非目标优惠时返回空字符串")
    var issuerName: String

    @Guide(description: "精炼优惠标题（突出核心立减/返现/奖品金额）；非目标优惠时返回空字符串")
    var title: String

    @Guide(description: "一句话优惠力度摘要；非目标优惠时返回空字符串")
    var benefitSummary: String

    @Guide(description: "门槛与限制条件列表；非目标优惠时返回空数组")
    var conditions: [String]

    @Guide(description: "仅当原文明确写出开始/开抢时间时填写（YYYY-MM-DD HH:mm 或 YYYY-MM-DD）；原文未提及具体时间时必须返回空字符串，严禁填入基准时间")
    var startTime: String

    @Guide(description: "仅当原文明确写出截止时间、日期区间（如9月20日-10月31日、2026年8-12月、有效期为09月，取结束日期）或相对有效期时填写（YYYY-MM-DD HH:mm 或 YYYY-MM-DD）；原文完全无日期或时间词时必须返回空字符串，严禁填入基准时间")
    var expireTime: String

    @Guide(description: "仅当原文包含日期或时间词时摘录该时间词片段；原文无时间表述时必须返回空字符串")
    var rawTimeText: String

    @Guide(description: "仅填写原文中的纯优惠码、兑换码或App口令（不要填 http/https 链接，严禁编造），无则返回空数组")
    var codesAndPassphrases: [String]

    @Guide(description: "原文或图片中出现的精确活动链接或兑换 URL（严禁编造），无则返回空数组")
    var links: [String]

    @Guide(description: "优惠形态二选一：只要需要用户先去“累计消费满X元/满X笔/刷卡达标/境外消费返%”之后才发奖（哪怕奖品叫刷卡金券或立减金）一律填 campaign；只有已经达标发来券码或点链接即可直接领取/兑换、无需先刷卡累计的才填 reward")
    var offerKind: String

    @Guide(description: "仅 campaign 填写周期：one_time（一次性/某截止日前）、daily（每日）、weekly（每周）、monthly（每月）；reward 留空")
    var recurrence: String

    @Guide(description: "周期补充说明（如“每周三”“每月限1次”），无则留空")
    var recurrenceNote: String

    @Guide(description: "仅 campaign 填写消费门槛单位：cny（满X元人民币，如满5000元/满2万元）、usd（满X美元）、count（满X笔或X次）、points（累计X里程或X积分）、checklist（无具体数值）；reward 留空")
    var progressUnit: String

    @Guide(description: "仅 campaign 填写需要消费达标的任务门槛数值（如消费满20000元填 20000，满3笔填 3）。严禁填入奖励金额（如5元、88元）或单笔最高抵扣额；无消费门槛或 reward 必须填 0")
    var targetValue: Double

    @Guide(description: "仅 campaign 存在多档位时填写，格式“数值:对应奖励”，如 [\"5000:多倍积分券\", \"20000:30元刷卡金\"]；无则空数组")
    var tiersSummary: [String]

    @Guide(description: "仅 campaign 填写达标后的奖励内容（如“50元刷卡金”“800元机票券”）；reward 留空")
    var rewardDescription: String

    @Guide(description: "仅 campaign 填写奖励发放时间或领取规则（如“次月15日前入账”“次月抽奖领取”）；reward 留空")
    var payoutTiming: String

    @Guide(description: "如果该消息宣布用户已在某项活动中达标、完成档位或获得活动奖励（如“恭喜在月月刷达标档位2”“活动已达标”），填 true，否则 false")
    var isCompletionNotice: Bool

    @Guide(description: "当 isCompletionNotice 为 true 时，填写所达成的原活动简称（如“支付有礼月月刷”“亚洲欧洲消费返2%”）；否则留空")
    var completedCampaignHint: String

    @Guide(description: "一句话简明参与方式（如 App 或小程序入口路径，不要分步编号，不要写客服热线；若已有明确链接/券码可返回空字符串）")
    var participationGuide: String
}

// MARK: - Cloud / LAN API Decodable Payloads

struct CloudExtractionPayload: Decodable {
    let messageType: String?
    let isDeal: Bool
    let offerKind: String?
    let recurrence: String?
    let recurrenceNote: String?
    let progressUnit: String?
    let targetValue: Double?
    let tiersSummary: [String]?
    let rewardDescription: String?
    let payoutTiming: String?
    let isCompletionNotice: Bool?
    let completedCampaignHint: String?
    let confidence: Double?
    let reason: String?
    let domain: String?
    let issuerName: String?
    let title: String?
    let benefitSummary: String?
    let conditions: [String]?
    let startTime: String?
    let expireTime: String?
    let rawTimeText: String?
    let codesAndPassphrases: [String]?
    let links: [String]?
    let participationGuide: String?

    enum CodingKeys: String, CodingKey {
        case messageType, isDeal, offerKind, recurrence, recurrenceNote, progressUnit
        case targetValue, tiersSummary, rewardDescription, payoutTiming
        case isCompletionNotice, completedCampaignHint, confidence, reason
        case domain, issuerName, title, benefitSummary, conditions
        case startTime, expireTime, rawTimeText, codesAndPassphrases, links, participationGuide
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decodeFlexibleDouble(_ key: CodingKeys) -> Double? {
            if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
            if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(i) }
            if let s = try? c.decodeIfPresent(String.self, forKey: key) {
                return Double(s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
            }
            return nil
        }
        func decodeFlexibleBool(_ key: CodingKeys) -> Bool? {
            if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b }
            if let s = try? c.decodeIfPresent(String.self, forKey: key) {
                let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if low == "true" || low == "1" { return true }
                if low == "false" || low == "0" { return false }
            }
            if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i != 0 }
            return nil
        }
        func decodeStringArray(_ key: CodingKeys) -> [String]? {
            if let arr = try? c.decodeIfPresent([String].self, forKey: key) { return arr }
            if let single = try? c.decodeIfPresent(String.self, forKey: key), !single.isEmpty { return [single] }
            return nil
        }

        messageType = try? c.decodeIfPresent(String.self, forKey: .messageType)
        isDeal = decodeFlexibleBool(.isDeal) ?? false
        offerKind = try? c.decodeIfPresent(String.self, forKey: .offerKind)
        recurrence = try? c.decodeIfPresent(String.self, forKey: .recurrence)
        recurrenceNote = try? c.decodeIfPresent(String.self, forKey: .recurrenceNote)
        progressUnit = try? c.decodeIfPresent(String.self, forKey: .progressUnit)
        targetValue = decodeFlexibleDouble(.targetValue)
        tiersSummary = decodeStringArray(.tiersSummary)
        rewardDescription = try? c.decodeIfPresent(String.self, forKey: .rewardDescription)
        payoutTiming = try? c.decodeIfPresent(String.self, forKey: .payoutTiming)
        isCompletionNotice = decodeFlexibleBool(.isCompletionNotice)
        completedCampaignHint = try? c.decodeIfPresent(String.self, forKey: .completedCampaignHint)
        confidence = decodeFlexibleDouble(.confidence)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        domain = try? c.decodeIfPresent(String.self, forKey: .domain)
        issuerName = try? c.decodeIfPresent(String.self, forKey: .issuerName)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        benefitSummary = try? c.decodeIfPresent(String.self, forKey: .benefitSummary)
        conditions = decodeStringArray(.conditions)
        startTime = try? c.decodeIfPresent(String.self, forKey: .startTime)
        expireTime = try? c.decodeIfPresent(String.self, forKey: .expireTime)
        rawTimeText = try? c.decodeIfPresent(String.self, forKey: .rawTimeText)
        codesAndPassphrases = decodeStringArray(.codesAndPassphrases)
        links = decodeStringArray(.links)
        participationGuide = try? c.decodeIfPresent(String.self, forKey: .participationGuide)
    }
}

struct CloudDenseTriageItem: Decodable {
    let id: Int
    let isDeal: Bool
}

struct CloudBatchTriagePayload: Decodable {
    let hits: [Int]?
    let items: [CloudDenseTriageItem]?
}

struct CloudSingleTriagePayload: Decodable {
    let isDeal: Bool
}

struct CloudProgressPayload: Decodable {
    let currentValue: Double?
    let targetValue: Double?
    let isCompleted: Bool?
    let summaryNote: String?
}

struct CloudOfferCardPayload: Decodable {
    let issuerName: String?
    let title: String?
    let details: String?
}

struct CloudOfferSplitPayload: Decodable {
    let cards: [CloudOfferCardPayload]?
    let segments: [String]?
}
