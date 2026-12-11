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

@Generable
private struct AFMProgressExtraction {
    @Guide(description: "从截图或文本中解析出的当前已完成进度数值（金额或笔数，未明确出现数字时填 -1）")
    var currentValue: Double

    @Guide(description: "目标达标数值（金额或笔数，未明确出现时填 -1）")
    var targetValue: Double

    @Guide(description: "页面或文本是否明确显示该活动已经达标、已完成或已解锁奖励")
    var isCompleted: Bool

    @Guide(description: "一句话简述解析到的进度信息，如：当前已累计消费 ¥12,450 / ¥20,000")
    var summaryNote: String
}

public enum AppleAIAvailabilityStatus: Equatable, Sendable {
    case available(modelName: String, supportsVision: Bool, contextSize: Int)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

@Generable
private struct AFMTriageResult {
    @Guide(description: "是否为银行、卡组织(美国运通/Visa/万事达/JCB/银联)、各类支付平台(微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay等)、或航空公司发起的真实可赚取优惠、免息/返现或礼遇。验证码、取件码、普通动账提醒、仅打折仍需付利息的分期/贷款、保险理财广告一律为 false。")
    var isDeal: Bool
}

@Generable
private struct AFMOfferCard {
    @Guide(description: "该张卡片或活动的真正发起机构（注意：微信转发卡片底部的署名如“中国农业银行”才是发起机构）")
    var issuerName: String

    @Guide(description: "该条活动的完整主标题（名额限制、单条规则说明绝对不要单独作为一条活动）")
    var title: String

    @Guide(description: "归属于该活动的所有补充细节、消费门槛、名额限制与时间说明（合并为一句，不要拆成多条）")
    var details: String
}

@Generable
private struct AFMOfferSplit {
    @Guide(description: "只输出彼此完全独立的不同优惠活动列表（例如微信截图中有 2 张不同活动卡片则严格返回 2 条；单张海报只返回 1 条；同一活动的多条 bullet 规则必须合并在同一条的 details 内，绝不拆条、绝不重复）")
    var cards: [AFMOfferCard]
}

@Generable
private struct AFMDenseTriageItem {
    @Guide(description: "局部序号 1..N")
    var id: Int

    @Guide(description: "是否为目标优惠活动或领奖通知")
    var isDeal: Bool
}

@Generable
private struct AFMDenseBatchTriage {
    @Guide(description: "必须按顺序逐条输出本批每一条消息（1..N）的判定结果，不得遗漏任何序号")
    var items: [AFMDenseTriageItem]
}

@Generable
private struct AFMDuplicateVerdict {
    @Guide(description: "这两条记录是否描述同一个机构发起的同一个优惠活动或同一份权益（允许短信与微信海报措辞不同，但不同月份期次、不同档位或不同券码必须为 false）")
    var isSameOffer: Bool
}

@Generable
private struct AFMIntentAndKind {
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
private struct AFMRewardExtraction {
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
private struct AFMCampaignExtraction {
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
private struct AFMDealExtraction {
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

private struct CloudExtractionPayload: Decodable {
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

private struct CloudDenseTriageItem: Decodable {
    let id: Int
    let isDeal: Bool
}

private struct CloudBatchTriagePayload: Decodable {
    let hits: [Int]?
    let items: [CloudDenseTriageItem]?
}

private struct CloudSingleTriagePayload: Decodable {
    let isDeal: Bool
}

private struct CloudProgressPayload: Decodable {
    let currentValue: Double?
    let targetValue: Double?
    let isCompleted: Bool?
    let summaryNote: String?
}

private struct CloudOfferCardPayload: Decodable {
    let issuerName: String?
    let title: String?
    let details: String?
}

private struct CloudOfferSplitPayload: Decodable {
    let cards: [CloudOfferCardPayload]?
    let segments: [String]?
}

public final class AIAnalyzerService: Sendable {
    /// Dedicated high-concurrency session (macOS `URLSession.shared` caps `httpMaximumConnectionsPerHost` at 6).
    private let cloudURLSession: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 32
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 180
        self.cloudURLSession = URLSession(configuration: config)
    }

    public func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            if #available(macOS 27.0, iOS 27.0, *) {
                return .available(
                    modelName: model.variant.displayName,
                    supportsVision: model.capabilities.contains(.vision),
                    contextSize: model.contextSize
                )
            }
            return .available(modelName: "Apple Intelligence", supportsVision: false, contextSize: model.contextSize)
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(reason: "当前 Mac 硬件不支持 Apple Intelligence")
            case .appleIntelligenceNotEnabled:
                return .unavailable(reason: "尚未在「系统设置 → Apple 智能与 Siri」中开启 Apple Intelligence")
            case .modelNotReady:
                return .unavailable(reason: "本机 Apple AI 模型正在下载或准备中，请稍后再试")
            @unknown default:
                return .unavailable(reason: "本机 Apple AI 暂不可用")
            }
        }
    }

    public func isApplePCCAvailable() -> Bool {
        if #available(macOS 27.0, iOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable
        }
        return false
    }

    public func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        skipStage1Triage: Bool = true
    ) async throws -> DealAnalysisResult {
        let activeMode = overrideMode ?? settings.aiEngineMode
        async let ocrTask = VisionOCRService.recognizeText(from: input.imageURLs)
        async let qrTask = VisionOCRService.detectQRCodes(from: input.imageURLs)
        let ocrText = await ocrTask
        let detectedQRCodes = await qrTask
        let instructions = buildInstructions(
            settings: settings,
            anchorDate: input.receivedAt,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples
        )

        switch activeMode {
        case .appleOnDevice:
            return try await analyzeWithAppleOnDevice(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                instructions: instructions,
                settings: settings,
                skipStage1Triage: skipStage1Triage
            )
        case .applePCC:
            return try await analyzeWithApplePCC(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                instructions: instructions,
                settings: settings
            )
        case .cloudAPI:
            return try await analyzeWithCloudAPI(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                instructions: instructions,
                settings: settings
            )
        }
    }

    /// Manual import entry point supporting multi-card screenshots (e.g., WeChat chat screenshots containing 2-4
    /// forwarded bank cards) and multi-offer pasted lists. Splits distinct offers first, then extracts each independently.
    public func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil
    ) async throws -> [DealAnalysisResult] {
        let activeMode = overrideMode ?? settings.aiEngineMode
        async let ocrTask = VisionOCRService.recognizeText(from: input.imageURLs)
        async let qrTask = VisionOCRService.detectQRCodes(from: input.imageURLs)
        let ocrText = await ocrTask
        let detectedQRCodes = await qrTask

        let segments = await splitIntoOfferSegments(
            input: input,
            ocrText: ocrText,
            settings: settings,
            activeMode: activeMode
        )

        // Single offer (or split not needed): run the full multimodal single-item pipeline directly.
        if segments.count <= 1 {
            let instructions = buildInstructions(
            settings: settings,
            anchorDate: input.receivedAt,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples
        )
            let single: DealAnalysisResult
            switch activeMode {
            case .appleOnDevice:
                single = try await analyzeWithAppleOnDevice(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    instructions: instructions,
                    settings: settings,
                    skipStage1Triage: true
                )
            case .applePCC:
                single = try await analyzeWithApplePCC(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    instructions: instructions,
                    settings: settings
                )
            case .cloudAPI:
                single = try await analyzeWithCloudAPI(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    instructions: instructions,
                    settings: settings
                )
            }
            return [single]
        }

        // Multiple distinct offers detected: extract each segment independently (text-isolated so cards never bleed
        // into each other), then attach the original poster/QR entries onto each extracted offer.
        let qrAndPosterEntries: [ActionEntry] = {
            var list: [ActionEntry] = []
            var covered = Set<String>()
            for qr in detectedQRCodes {
                covered.insert(qr.imagePath)
                list.append(ActionEntry(
                    kind: .qrCode,
                    label: "海报二维码",
                    value: qr.payload,
                    isShortURL: DeduplicationService.isShortURL(qr.payload),
                    verifiedInSource: true,
                    imagePath: qr.imagePath
                ))
            }
            for url in input.imageURLs where !covered.contains(url.path) {
                list.append(ActionEntry(
                    kind: .qrCode,
                    label: "活动海报 / 扫码图",
                    value: "",
                    isShortURL: false,
                    verifiedInSource: true,
                    imagePath: url.path
                ))
            }
            return list
        }()

        var results: [DealAnalysisResult] = []
        for segment in segments.prefix(8) {
            let segInput = DealAnalysisInput(
                sender: input.sender,
                text: segment,
                imageURLs: [],
                receivedAt: input.receivedAt,
                sourceKind: input.sourceKind,
                sourceMessageID: input.sourceMessageID,
                userHint: input.userHint
            )
            do {
                var res = try await analyze(
                    input: segInput,
                    settings: settings,
                    overrideMode: activeMode,
                    skipStage1Triage: true
                )
                if res.isDeal {
                    if !qrAndPosterEntries.isEmpty {
                        res.actionEntries.append(contentsOf: qrAndPosterEntries)
                    }
                    if res.ocrText.isEmpty && !ocrText.isEmpty {
                        res.ocrText = ocrText
                    }
                    results.append(res)
                }
            } catch {
                continue
            }
        }

        if results.isEmpty {
            let fallback = try await analyze(input: input, settings: settings, overrideMode: activeMode, skipStage1Triage: true)
            return [fallback]
        }
        return results
    }

    private func splitIntoOfferSegments(
        input: DealAnalysisInput,
        ocrText: String,
        settings: AppSettings,
        activeMode: AIEngineMode
    ) async -> [String] {
        let combined = [input.text, ocrText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard combined.count >= 24 else { return [] }

        let splitInstructions = """
        请识别这份内容（或截图）中有几条彼此完全独立的银行/卡组织/支付平台/航司优惠活动（例如微信群截图里的 2 张转发卡片就是 2 条活动，单张海报就是 1 条活动）。
        严格遵守：
        1. 一张活动卡片 = cards 里的 1 个对象。绝对不要把同一张卡片里的“●名额限2.5万份”“●领取后限当日使用”这类 bullet 规则拆成独立活动，它们必须全部合并进该卡片的 details 字段！
        2. issuerName 填该卡片真正的发起机构（微信转发卡片底部图标旁的名字如“中国农业银行”才是发起机构，即使标题里提到“京东支付”也填“中国农业银行”）。
        3. 绝对不要重复输出同一张卡片；忽略手机状态栏时间、聊天时间（如 01:32）和系统截屏限制提示。
        """
        let promptBody = buildPromptBody(
            input: input,
            ocrText: ocrText,
            maxOCRChars: activeMode == .appleOnDevice ? 2400 : 6000
        )

        func formatUniqueCards(_ cards: [(issuer: String, title: String, details: String)]) -> [String] {
            var keptNormTitles: [String] = []
            var formatted: [String] = []
            // Prefer longer, cleaner titles first so garbled banner OCR echoes (e.g. "消进价享多倍" vs "消费进阶享多倍福气值") drop cleanly.
            let sortedCards = cards.sorted { $0.title.count > $1.title.count }
            for card in sortedCards {
                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let issuer = card.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
                let details = card.details.trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.count >= 4 else { continue }
                // Skip fragment bullet lines that somehow slipped through as standalone titles.
                if title.hasPrefix("名额限") || title.hasPrefix("领取后限") || title.hasPrefix("先领先得") || title.hasPrefix("当日领") {
                    continue
                }
                let normTitle = title.lowercased().replacingOccurrences(of: " ", with: "")
                let charSet = Set(normTitle)
                let isNearDuplicate = keptNormTitles.contains { existing in
                    if existing == normTitle || existing.contains(normTitle) || normTitle.contains(existing) {
                        return true
                    }
                    let existingSet = Set(existing)
                    let minCount = min(charSet.count, existingSet.count)
                    guard minCount > 0 else { return false }
                    let overlap = Double(charSet.intersection(existingSet).count) / Double(minCount)
                    return overlap >= 0.72
                }
                if isNearDuplicate { continue }
                keptNormTitles.append(normTitle)
                let prefix = issuer.isEmpty ? "" : "【\(issuer)】"
                let body = details.isEmpty ? "\(prefix)\(title)" : "\(prefix)\(title)。\(details)"
                formatted.append(body)
            }
            return formatted.count >= 2 ? formatted : []
        }

        do {
            switch activeMode {
            case .appleOnDevice:
                let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
                guard model.isAvailable else { return [] }
                let session = LanguageModelSession(model: model, instructions: splitInstructions)
                let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 420)
                let cards: [AFMOfferCard]
                if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), let firstImage = input.imageURLs.first {
                    let resp = try await session.respond(generating: AFMOfferSplit.self, options: options) {
                        promptBody
                        Attachment(imageURL: firstImage)
                    }
                    cards = resp.content.cards
                } else {
                    let resp = try await session.respond(to: promptBody, generating: AFMOfferSplit.self, options: options)
                    cards = resp.content.cards
                }
                return formatUniqueCards(cards.map { ($0.issuerName, $0.title, $0.details) })

            case .applePCC:
                guard #available(macOS 27.0, iOS 27.0, *) else { return [] }
                let pcc = PrivateCloudComputeLanguageModel()
                guard pcc.isAvailable else { return [] }
                let session = LanguageModelSession(model: pcc, instructions: splitInstructions)
                let cards: [AFMOfferCard]
                if let firstImage = input.imageURLs.first {
                    let resp = try await session.respond(generating: AFMOfferSplit.self) {
                        promptBody
                        Attachment(imageURL: firstImage)
                    }
                    cards = resp.content.cards
                } else {
                    let resp = try await session.respond(to: promptBody, generating: AFMOfferSplit.self)
                    cards = resp.content.cards
                }
                return formatUniqueCards(cards.map { ($0.issuerName, $0.title, $0.details) })

            case .cloudAPI:
                let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
                if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
                    return []
                }
                let jsonPrompt = """
                \(splitInstructions)
                严格只返回合法 JSON 对象，字符串值内不要出现英文双引号 "：
                {"cards": [{"issuerName": "中国农业银行", "title": "活动1完整标题", "details": "该卡片的全部门槛、名额与时间"}]}
                """
                let raw = try await invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: jsonPrompt,
                    userText: promptBody,
                    imageURLs: input.imageURLs,
                    maxTokens: 768
                )
                let payload = try decodeJSONWithQuoteRepair(CloudOfferSplitPayload.self, from: raw)
                if let cards = payload.cards, !cards.isEmpty {
                    return formatUniqueCards(cards.map { ($0.issuerName ?? "", $0.title ?? "", $0.details ?? "") })
                }
                let segs = (payload.segments ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.count >= 8 }
                return segs.count >= 2 ? segs : []
            }
        } catch {
            return []
        }
    }

    /// Partitions text messages into dense triage batches capped by both item count and total characters
    /// to preserve 100% recall while accelerating historical backfills by ~2.2x.
    public static func makeDenseTriageChunks<T>(
        items: [T],
        maxCount: Int = 6,
        maxChars: Int = 1200,
        textLength: (T) -> Int
    ) -> [[T]] {
        guard !items.isEmpty else { return [] }
        var chunks: [[T]] = []
        var current: [T] = []
        var currentChars = 0

        for item in items {
            let len = textLength(item)
            if !current.isEmpty && (current.count >= maxCount || currentChars + len > maxChars) {
                chunks.append(current)
                current = []
                currentChars = 0
            }
            current.append(item)
            currentChars += len
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Dense batch Stage-1 triage for on-device Apple AI historical backfills.
    /// Automatically falls back to single-item triage if a batch triggers safety guardrails or omits any index.
    public func triageChunkWithAppleOnDevice(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        guard !texts.isEmpty else { return [] }
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            let err = NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用，请在系统设置中开启或切换至云端 AI API"
            ])
            return Array(repeating: .failure(err), count: texts.count)
        }

        if texts.count == 1 {
            return [await singleTriageWithAppleOnDevice(text: texts[0], model: model, settings: settings)]
        }

        let triageInstructions = buildTriageInstructions(settings: settings)
            + "\n逐条输出 1 到 \(texts.count) 每条短信的判定结果，不得遗漏任何编号。"
        let prompt = texts.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        do {
            let session = LanguageModelSession(model: model, instructions: triageInstructions)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: max(96, texts.count * 32))
            let response = try await session.respond(to: prompt, generating: AFMDenseBatchTriage.self, options: options)

            var mapped: [Int: Bool] = [:]
            for item in response.content.items where item.id >= 1 && item.id <= texts.count {
                mapped[item.id] = item.isDeal
            }

            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for idx in 0..<texts.count {
                if let verdict = mapped[idx + 1] {
                    results.append(.success(verdict))
                } else {
                    // Fallback for any omitted index so no message is ever silently skipped.
                    results.append(await singleTriageWithAppleOnDevice(text: texts[idx], model: model, settings: settings))
                }
            }
            return results
        } catch {
            // Safety guardrail or transient error on one message in the batch: isolate by falling back per item.
            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for text in texts {
                results.append(await singleTriageWithAppleOnDevice(text: text, model: model, settings: settings))
            }
            return results
        }
    }

    private func singleTriageWithAppleOnDevice(
        text: String,
        model: SystemLanguageModel,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let triageInstructions = buildTriageInstructions(settings: settings)
        let session = LanguageModelSession(model: model, instructions: triageInstructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
        do {
            let res = try await session.respond(to: text, generating: AFMTriageResult.self, options: options)
            return .success(res.content.isDeal)
        } catch {
            return .failure(error)
        }
    }

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先填写 API Key"])
        }
        let sample = DealAnalysisInput(
            sender: "95555",
            text: "【招商银行】满100减30信用卡立减活动，今晚23:59截止，优惠码 CMB30",
            receivedAt: Date(),
            sourceKind: .manualPaste
        )
        let instructions = buildInstructions(settings: settings, anchorDate: Date(), userHint: nil)
        let result = try await analyzeWithCloudAPI(
            input: sample,
            ocrText: "",
            detectedQRCodes: [],
            instructions: instructions,
            settings: settings,
            overrideKey: trimmedKey
        )
        return "连接成功（\(result.providerName)）"
    }

    /// Compact batch Stage-1 triage for Cloud / LAN AI APIs (`{"hits":[2,5]}`).
    /// Returns only hit indices (~1.5 output tokens/msg instead of ~10) for 2-3x faster throughput,
    /// while falling back per item if the batch call fails or returns malformed JSON.
    public func triageChunkWithCloudAPI(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        guard !texts.isEmpty else { return [] }
        let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            return Array(repeating: .failure(err), count: texts.count)
        }

        if texts.count == 1 {
            return [await singleTriageWithCloudAPI(text: texts[0], apiKey: apiKey, settings: settings)]
        }

        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        下面共有 \(texts.count) 条带局部编号（1 到 \(texts.count)）的短信，请逐条独立判断。
        只返回命中目标优惠的编号数组（全部非目标优惠时返回空数组 []）。严格只输出合法 JSON 对象，不要包含 Markdown 代码块或任何多余文字：
        {"hits": [2, 5]}
        """
        let userText = texts.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        do {
            let raw = try await invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: [],
                maxTokens: max(80, texts.count * 8)
            )
            let payload = try decodeJSONWithQuoteRepair(CloudBatchTriagePayload.self, from: raw)
            if let hits = payload.hits {
                let hitSet = Set(hits.filter { $0 >= 1 && $0 <= texts.count })
                return (1...texts.count).map { .success(hitSet.contains($0)) }
            }
            if let items = payload.items {
                var mapped: [Int: Bool] = [:]
                for item in items where item.id >= 1 && item.id <= texts.count {
                    mapped[item.id] = item.isDeal
                }
                var results: [Result<Bool, Error>] = []
                results.reserveCapacity(texts.count)
                for idx in 0..<texts.count {
                    if let verdict = mapped[idx + 1] {
                        results.append(.success(verdict))
                    } else {
                        results.append(await singleTriageWithCloudAPI(text: texts[idx], apiKey: apiKey, settings: settings))
                    }
                }
                return results
            }
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "批量快筛缺少 hits 字段"])
        } catch {
            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for text in texts {
                results.append(await singleTriageWithCloudAPI(text: text, apiKey: apiKey, settings: settings))
            }
            return results
        }
    }

    private func singleTriageWithCloudAPI(
        text: String,
        apiKey: String,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        严格只返回合法 JSON：{"isDeal": true} 或 {"isDeal": false}
        """
        do {
            let payload: CloudSingleTriagePayload = try await withRetry(maxAttempts: 3) {
                let raw = try await self.invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: text,
                    imageURLs: [],
                    maxTokens: 32
                )
                return try self.decodeJSONWithQuoteRepair(CloudSingleTriagePayload.self, from: raw)
            }
            return .success(payload.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - On-Device Apple AI (Two-Stage Fast Triage -> Full Extraction)

    private func analyzeWithAppleOnDevice(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        instructions: String,
        settings: AppSettings,
        skipStage1Triage: Bool = false
    ) async throws -> DealAnalysisResult {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用，请在系统设置中开启或切换至云端 AI API"
            ])
        }

        let providerLabel: String
        if #available(macOS 27.0, iOS 27.0, *) {
            providerLabel = "本机 Apple AI (\(model.variant.displayName))"
        } else {
            providerLabel = "本机 Apple AI"
        }

        let promptBody = buildPromptBody(input: input, ocrText: ocrText, maxOCRChars: 2400)

        // Stage 1: Ultra-fast Bool-only AI triage for single real-time text messages (~250ms).
        if !skipStage1Triage && input.imageURLs.isEmpty && (input.userHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            let triageInstructions = buildTriageInstructions(settings: settings)
            let triageSession = LanguageModelSession(model: model, instructions: triageInstructions)
            let fastOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
            let triage = try await triageSession.respond(to: promptBody, generating: AFMTriageResult.self, options: fastOptions).content

            if !triage.isDeal {
                return DealAnalysisResult(
                    isDeal: false,
                    offerKind: .reward,
                    campaignDetails: nil,
                    isCompletionNotice: false,
                    completedCampaignHint: "",
                    confidence: 0.0,
                    reason: "快筛判定为非目标优惠",
                    issuerName: "",
                    domain: .bank,
                    title: "",
                    benefitSummary: "",
                    conditions: [],
                    startTime: nil,
                    expireTime: nil,
                    rawTimeText: "",
                    actionEntries: [],
                    needsReview: false,
                    ocrText: ocrText,
                    providerName: providerLabel
                )
            }
        }

        // Stage 2A: Lightweight intent, issuer & offerKind routing pass.
        // Short-circuits immediately on non-actionable noise (~75% fewer output tokens on rejected ads)
        // and routes real deals to a dedicated Reward or Campaign schema to eliminate cross-field bleed.
        let session = LanguageModelSession(model: model, instructions: instructions)
        let routeOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)

        let routed: AFMIntentAndKind
        if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), !input.imageURLs.isEmpty {
            let images = Array(input.imageURLs.prefix(3))
            let response = try await session.respond(generating: AFMIntentAndKind.self, options: routeOptions) {
                promptBody
                for imageURL in images {
                    Attachment(imageURL: imageURL)
                }
            }
            routed = response.content
        } else {
            let response = try await session.respond(to: promptBody, generating: AFMIntentAndKind.self, options: routeOptions)
            routed = response.content
        }

        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let routedIsDeal = routed.isDeal && !nonActionableTypes.contains(routed.messageType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())

        if !routedIsDeal {
            return finalizeResult(
                isDeal: false,
                offerKindRaw: routed.offerKind,
                recurrenceRaw: "",
                recurrenceNote: "",
                progressUnitRaw: "",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain,
                issuerRaw: routed.issuerName,
                title: "",
                benefitSummary: "",
                conditions: [],
                startTimeRaw: "",
                expireTimeRaw: "",
                rawTimeText: "",
                codes: [],
                links: [],
                participationGuide: "",
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel
            )
        }

        // Stage 2B: Reuse the prefilled KV-cached session to extract only the fields belonging to the routed kind.
        let resolvedKind = OfferKind.fromModelOutput(routed.offerKind)
        if resolvedKind == .campaign {
            let campaignOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 420)
            let details = try await session.respond(
                to: "请基于上述原文与图片，提取该【消费/任务达标活动（campaign）】的完整结构化字段。严禁将奖励金额填入 targetValue。",
                generating: AFMCampaignExtraction.self,
                options: campaignOptions
            ).content

            return finalizeResult(
                isDeal: true,
                offerKindRaw: "campaign",
                recurrenceRaw: details.recurrence,
                recurrenceNote: details.recurrenceNote,
                progressUnitRaw: details.progressUnit,
                targetValue: details.targetValue,
                tiersSummary: details.tiersSummary,
                rewardDescription: details.rewardDescription,
                payoutTiming: details.payoutTiming,
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: details.links,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel
            )
        } else {
            let rewardOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 320)
            let details = try await session.respond(
                to: "请基于上述原文与图片，提取该【即时奖励/券码/礼遇（reward）】的结构化字段。",
                generating: AFMRewardExtraction.self,
                options: rewardOptions
            ).content

            return finalizeResult(
                isDeal: true,
                offerKindRaw: "reward",
                recurrenceRaw: "",
                recurrenceNote: "",
                progressUnitRaw: "",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: details.isCompletionNotice,
                completedCampaignHint: details.completedCampaignHint,
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: details.links,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel
            )
        }
    }

    /// Lightweight gray-zone LLM deduplication judge for same-issuer offers whose wording differs
    /// across channels (e.g., bank SMS vs. WeChat forwarded poster). Safely defaults to `false` on errors.
    public func judgeSameOffer(
        candidate: DealItem,
        existing: DealItem,
        settings: AppSettings
    ) async -> Bool {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let expA = existing.expireTime.map { formatter.string(from: $0) } ?? "未注明"
        let expB = candidate.expireTime.map { formatter.string(from: $0) } ?? "未注明"

        let instructions = """
        你是优惠活动去重裁判。请判断下面两条来自同一机构的记录是否描述【同一个优惠活动或同一份权益】。
        - 同一活动在短信与微信海报中措辞不同 → true
        - 不同月份期次、不同消费档位、不同券码或明显不同的福利内容 → false
        拿不准时宁可判 false（保留两条）。
        """
        let prompt = """
        记录 A（已有）：
        - 机构：\(existing.issuerName)
        - 标题：\(existing.title)
        - 力度：\(existing.benefitSummary)
        - 截止：\(expA)
        - 摘要：\(String(existing.rawText.prefix(160)))

        记录 B（新发现）：
        - 机构：\(candidate.issuerName)
        - 标题：\(candidate.title)
        - 力度：\(candidate.benefitSummary)
        - 截止：\(expB)
        - 摘要：\(String(candidate.rawText.prefix(160)))
        """

        do {
            switch settings.aiEngineMode {
            case .appleOnDevice, .applePCC:
                let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
                guard model.isAvailable else { return false }
                let session = LanguageModelSession(model: model, instructions: instructions)
                let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 24)
                let verdict = try await session.respond(to: prompt, generating: AFMDuplicateVerdict.self, options: options).content
                return verdict.isSameOffer
            case .cloudAPI:
                let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
                if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
                    return false
                }
                struct VerdictJSON: Decodable { let isSameOffer: Bool }
                let raw = try await invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: "\(instructions)\n严格只返回合法 JSON：{\"isSameOffer\": true} 或 {\"isSameOffer\": false}",
                    userText: prompt,
                    imageURLs: [],
                    maxTokens: 32
                )
                return try decodeJSONWithQuoteRepair(VerdictJSON.self, from: raw).isSameOffer
            }
        } catch {
            return false
        }
    }

    // MARK: - Apple Private Cloud Compute (macOS 27+)

    private func analyzeWithApplePCC(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        instructions: String,
        settings: AppSettings
    ) async throws -> DealAnalysisResult {
        guard #available(macOS 27.0, iOS 27.0, *) else {
            throw NSError(domain: "DealRadar.AI", code: 501, userInfo: [
                NSLocalizedDescriptionKey: "Apple 私有云计算需要 macOS 27 或更高版本"
            ])
        }
        let pcc = PrivateCloudComputeLanguageModel()
        guard pcc.isAvailable else {
            throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "Apple 私有云计算当前不可用（请检查网络连接或系统状态）"
            ])
        }

        let promptBody = buildPromptBody(input: input, ocrText: ocrText)
        let session = LanguageModelSession(model: pcc, instructions: instructions)
        let extracted: AFMDealExtraction
        if !input.imageURLs.isEmpty {
            let images = Array(input.imageURLs.prefix(3))
            let response = try await session.respond(generating: AFMDealExtraction.self) {
                promptBody
                for imageURL in images {
                    Attachment(imageURL: imageURL)
                }
            }
            extracted = response.content
        } else {
            let response = try await session.respond(to: promptBody, generating: AFMDealExtraction.self)
            extracted = response.content
        }

        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let extractedIsDeal = extracted.isDeal && !nonActionableTypes.contains(extracted.messageType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())

        return finalizeResult(
            isDeal: extractedIsDeal,
            offerKindRaw: extracted.offerKind,
            recurrenceRaw: extracted.recurrence,
            recurrenceNote: extracted.recurrenceNote,
            progressUnitRaw: extracted.progressUnit,
            targetValue: extracted.targetValue,
            tiersSummary: extracted.tiersSummary,
            rewardDescription: extracted.rewardDescription,
            payoutTiming: extracted.payoutTiming,
            isCompletionNotice: extracted.isCompletionNotice,
            completedCampaignHint: extracted.completedCampaignHint,
            confidence: extracted.confidence,
            reason: extracted.reason,
            domainRaw: extracted.domain,
            issuerRaw: extracted.issuerName,
            title: extracted.title,
            benefitSummary: extracted.benefitSummary,
            conditions: extracted.conditions,
            startTimeRaw: extracted.startTime,
            expireTimeRaw: extracted.expireTime,
            rawTimeText: extracted.rawTimeText,
            codes: extracted.codesAndPassphrases,
            links: extracted.links,
            participationGuide: extracted.participationGuide,
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: "Apple 私有云计算"
        )
    }

    // MARK: - User-Configured Cloud AI APIs

    private func analyzeWithCloudAPI(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        instructions: String,
        settings: AppSettings,
        overrideKey: String? = nil
    ) async throws -> DealAnalysisResult {
        let apiKey = overrideKey ?? KeychainService.loadAPIKey(for: settings.cloudProvider)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        let promptBody = buildPromptBody(input: input, ocrText: ocrText)
        let jsonInstruction = """
        \(instructions)

        严格只返回合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」），字段结构如下：
        {
          "messageType": "actionable_deal|card_or_limit_ad|enrollment_receipt|auto_credited_notice|insurance_or_wealth|other_noise",
          "isDeal": true/false,
          "offerKind": "campaign|reward",
          "recurrence": "one_time|daily|weekly|monthly",
          "recurrenceNote": "周期补充说明或空字符串",
          "progressUnit": "cny|usd|count|points|checklist",
          "targetValue": 0,
          "tiersSummary": ["5000:奖励说明"],
          "rewardDescription": "达标奖励说明",
          "payoutTiming": "奖励发放时间或规则",
          "isCompletionNotice": false,
          "completedCampaignHint": "已达成的原活动名或空字符串",
          "confidence": 0.0-1.0,
          "reason": "一句话理由",
          "domain": "银行|卡组织|支付平台|航司",
          "issuerName": "规范机构名（如招商银行、中国农业银行、美国运通、Visa、万事达、微信支付、支付宝、抖音支付、云闪付、京东支付、美团支付、中国国航）",
          "title": "精炼标题",
          "benefitSummary": "核心优惠力度",
          "conditions": ["条件1"],
          "startTime": "YYYY-MM-DD HH:mm 或空字符串",
          "expireTime": "YYYY-MM-DD HH:mm 或空字符串",
          "rawTimeText": "原文时间描述",
          "codesAndPassphrases": ["优惠码或口令"],
          "links": ["完整URL"],
          "participationGuide": "一句简明参与方式，不要分步编号，无则空字符串"
        }
        """

        let payload: CloudExtractionPayload = try await withRetry(maxAttempts: 3) {
            let rawJSONString = try await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: jsonInstruction,
                userText: promptBody,
                imageURLs: input.imageURLs,
                maxTokens: 1024
            )
            return try self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let effectiveIsDeal = payload.isDeal && !nonActionableTypes.contains(payloadType)

        let providerLabel = settings.isLocalOrLANEndpoint
            ? "局域网 AI · \(settings.cloudModel)"
            : "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"

        return finalizeResult(
            isDeal: effectiveIsDeal,
            offerKindRaw: payload.offerKind ?? "reward",
            recurrenceRaw: payload.recurrence ?? "one_time",
            recurrenceNote: payload.recurrenceNote ?? "",
            progressUnitRaw: payload.progressUnit ?? "checklist",
            targetValue: payload.targetValue ?? 0,
            tiersSummary: payload.tiersSummary ?? [],
            rewardDescription: payload.rewardDescription ?? "",
            payoutTiming: payload.payoutTiming ?? "",
            isCompletionNotice: payload.isCompletionNotice ?? false,
            completedCampaignHint: payload.completedCampaignHint ?? "",
            confidence: payload.confidence ?? 0.85,
            reason: payload.reason ?? "",
            domainRaw: payload.domain ?? "",
            issuerRaw: payload.issuerName ?? "",
            title: payload.title ?? "",
            benefitSummary: payload.benefitSummary ?? "",
            conditions: payload.conditions ?? [],
            startTimeRaw: payload.startTime ?? "",
            expireTimeRaw: payload.expireTime ?? "",
            rawTimeText: payload.rawTimeText ?? "",
            codes: payload.codesAndPassphrases ?? [],
            links: payload.links ?? [],
            participationGuide: payload.participationGuide ?? "",
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: providerLabel
        )
    }

    private func invokeCloudProvider(
        settings: AppSettings,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int
    ) async throws -> String {
        switch settings.cloudProvider {
        case .openAICompatible:
            return try await callOpenAICompatible(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs,
                isLocalOrLAN: settings.isLocalOrLANEndpoint,
                maxTokens: maxTokens
            )
        case .anthropic:
            return try await callAnthropic(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs,
                maxTokens: maxTokens
            )
        case .gemini:
            return try await callGemini(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs
            )
        }
    }

    private func callOpenAICompatible(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        isLocalOrLAN: Bool,
        maxTokens: Int = 1024
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        func sendRequest(includeImages: Bool, useJSONResponseFormat: Bool) async throws -> (Data, URLResponse) {
            let userPayload: Any
            if includeImages && !imageURLs.isEmpty {
                var blocks: [[String: Any]] = [["type": "text", "text": userText]]
                for imageURL in imageURLs.prefix(3) {
                    if let data = try? Data(contentsOf: imageURL) {
                        let mime = mimeType(for: imageURL)
                        blocks.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"]
                        ])
                    }
                }
                userPayload = blocks
            } else {
                userPayload = userText
            }

            var body: [String: Any] = [
                "model": model,
                "max_tokens": maxTokens,
                "temperature": useJSONResponseFormat ? 0 : 0.1,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPayload]
                ]
            ]
            if useJSONResponseFormat {
                body["response_format"] = ["type": "json_object"]
            }
            if isLocalOrLAN {
                // Disable thinking tokens on local llama.cpp/vLLM Qwen models for deterministic low-latency JSON.
                body["chat_template_kwargs"] = ["enable_thinking": false]
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await cloudURLSession.data(for: request)
        }

        var includeImages = !imageURLs.isEmpty
        var (data, response) = try await sendRequest(includeImages: includeImages, useJSONResponseFormat: true)
        // If a text-only LAN server rejects image_url with HTTP 400/422, seamlessly retry with local OCR text only.
        if includeImages, let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 422 {
            includeImages = false
            (data, response) = try await sendRequest(includeImages: false, useJSONResponseFormat: true)
        }
        // If a proxy/server fails strict server-side JSON validation (e.g. HTTP 502 structured_output_failed),
        // retry once without `response_format` and let client-side `extractJSONObject` parse it.
        if let http = response as? HTTPURLResponse, (http.statusCode == 502 || http.statusCode == 400 || http.statusCode == 422) {
            (data, response) = try await sendRequest(includeImages: includeImages, useJSONResponseFormat: false)
        }
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 OpenAI 兼容接口响应"])
        }
        return content
    }

    private func callAnthropic(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1024
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/v1/messages") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Anthropic Base URL"])
        }

        var contentBlocks: [[String: Any]] = []
        for imageURL in imageURLs.prefix(3) {
            if let data = try? Data(contentsOf: imageURL) {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": mimeType(for: imageURL),
                        "data": data.base64EncodedString()
                    ]
                ])
            }
        }
        contentBlocks.append(["type": "text", "text": userText])

        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [
                [
                    "type": "text",
                    "text": systemPrompt,
                    "cache_control": ["type": "ephemeral"]
                ]
            ],
            "messages": [
                ["role": "user", "content": contentBlocks]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 响应"])
        }
        return text
    }

    private func callGemini(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL]
    ) async throws -> String {
        guard let url = Self.buildGeminiEndpointURL(baseURL: baseURL, model: model) else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Gemini URL"])
        }

        var parts: [[String: Any]] = [["text": userText]]
        for imageURL in imageURLs.prefix(3) {
            if let data = try? Data(contentsOf: imageURL) {
                parts.append([
                    "inline_data": [
                        "mime_type": mimeType(for: imageURL),
                        "data": data.base64EncodedString()
                    ]
                ])
            }
        }

        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": ["responseMimeType": "application/json"]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let responseParts = content["parts"] as? [[String: Any]],
              let text = responseParts.first?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Gemini API 响应"])
        }
        return text
    }

    // MARK: - Prompting & Post-Validation

    private func buildTriageInstructions(settings: AppSettings) -> String {
        let enabled = settings.enabledDomains.map { domain -> String in
            switch domain {
            case .bank: "各大商业银行（信用卡与借记卡）"
            case .cardNetwork: "国际与国内卡组织（美国运通/Visa/万事达/JCB/中国银联）"
            case .payment: "各类支付平台与支付渠道（微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay/华为支付/数字人民币等）"
            case .airline: "各大航空公司"
            }
        }.joined(separator: "、")

        var text = """
        你是个人权益与优惠雷达的第一阶段【宽松初筛器】，请基于用户本质价值做第一性原理判断，不要局限于固定词汇表：
        只要短信通知用户【\(enabled)】或其官方合作权益服务商（例如龙腾出行/空港易行等代发的银行贵宾厅或礼遇）提供了一项用户可主动领取、兑换、报名、抽奖、消费达标获取或直接享受的真实福利、礼遇、回馈、省钱机会，或航司里程/银行积分即将到期兑换提醒（无论形式是立减、返现、券码、免息分期/净赚返现分期、多倍积分、里程到期提醒、贵宾厅、体检/洁牙/接送机/观演等高端礼遇、实物/红包兑换，或任何未列举过的新玩法），都必须判定 true。
        仅明确排除（判定 false）：验证码、登录/动账/转账/余额/还款/约定还款/账单提醒、临时或固定提额通知/邀请、一切办新卡或升级卡推销（哪怕附赠办卡礼）、仅利息/手续费打折（如分期3折/5折、透支转账手续费5折）或借钱/贷款/乐分易/首期免息借贷推销、仅消耗用户自有积分的常规积分抵现/积分抵扣/积分当钱花或高积分换普通日用品（如4800积分兑大米/牙膏，无额外立减或返现补贴）、保险/理财推销、纯“已报名成功”回执、无需任何操作的自动入账通知、无具体银行/航司官方署名的“积分清零/积分到期换商品”钓鱼诈骗短信（如【品兑好货】【用户通知】等陌生短链），以及与上述四类无关的酒店/票务/铁路/商品/快递/打车/政务/运营商广告（如希尔顿、淘票票、12306、中国电信）。
        原则：初筛宁宽勿严，拿不准或疑似目标机构相关权益一律判 true 交给下一阶段细审。
        """
        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\n用户偏好：\(settings.userPreferencePrompt)"
        }
        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")
        if !excluded.isEmpty {
            text += "\n排除关键字：\(excluded)"
        }
        return text
    }

    private func buildInstructions(
        settings: AppSettings,
        anchorDate: Date,
        userHint: String?,
        feedbackExamples: [UserFeedbackExample] = []
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        let enabledLabels = settings.enabledDomains.map { domain -> String in
            switch domain {
            case .bank: "各大商业银行（招行/建行/工行/中行/农行/交行/中信/平安/广发/浦发/兴业/光大/民生/邮储/汇丰等，分行归并至总行名如“中国农业银行”）"
            case .cardNetwork: "卡组织（美国运通/Visa/万事达/JCB/中国银联官方直接发起的活动与礼遇）"
            case .payment: "各类支付渠道（微信支付、支付宝、抖音支付、云闪付、京东支付、美团支付、Apple Pay、华为支付、数字人民币等所有支付平台）"
            case .airline: "各大航空公司（国航/南航/东航/海航/厦航/深航/川航/国泰/全日空等）"
            }
        }.joined(separator: "；")

        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")

        var lines: [String] = [
            "你是一个运行在 Mac 上的个人权益与优惠筛选助手。请完整阅读整条消息（及图片），基于第一性原理自主思考判断：这是谁提供的权益、用户能否通过行动获得真实价值、以及它属于活动还是奖励。",
            "基准时间：\(formatter.string(from: anchorDate))。仅当原文明确出现活动截止日期、月份（如“8月查看账单”“12月消费满100”“(12月)”“本月”“月底”均取该月最后一天 23:59）、日期区间（如“9月20日-10月31日”“8-12月”“有效期为09月”均取区间结束日）或相对有效期（如“今晚”“明天”“本周末”）时，才换算填写 startTime / expireTime；注意手机顶部状态栏时间（如 20:47）或消息发布时间（如消息详情下方 2026/12/10 20:10）不是活动截止时间，若未写明截止日期则 expireTime 必须返回空字符串，严禁填入基准时间或自行编造月底。",
            "【第一性原理价值判断（勿局限于枚举词表）】关注机构范围：\(enabledLabels)，以及由上述机构出资、经第三方权益服务商代发给持卡人/会员的专属权益（例如龙腾出行代发的银行信用卡机场贵宾厅券码）。只要消息满足两条本质标准：① 属于上述机构或其合作方给予用户的真实好处或防过期权益提醒（含现金/立减/返现/券码/多倍积分/航司里程即将到期兑换提醒/机场贵宾厅/体检洁牙/接送机/观演门票/实物或红包兑换/任何新型礼遇）；② 用户需要主动报名、刷卡达标、点击领取、凭码兑换、预约使用或及时兑换以防过期浪费——一律判定 messageType = actionable_deal 且 isDeal = true。",
            "【净增量价值原则（分期、透支、贷款与积分消费）】判断任何金融/积分活动，核心看用户是否获得额外的净新增收益：① 分期/贷款/透支类：如果只是利息或手续费打折（如“账单分期3折/5折”“现金分期利率5折”“透支转账手续费5折”“查分期资格”“乐分易预授信”）或“借钱首期免息”诱导借贷，用户依然要付息或背债，一律判 card_or_limit_ad 且 isDeal = false；仅真正商城 0 息免息分期或免息叠加满减/净赚返现才判 true。② 积分/里程消费类：银行诱导消耗自有积分按常规比例抵扣消费（如“积分抵现金”“积分抵现/积分抵扣最高10%/20元”“1000积分抵1元”“积分当钱花”）或商城常规高积分换大米/牙膏等日用品，银行未额外补贴、用户无净增量收益，一律判 other_noise 且 isDeal = false；但如果附带**额外加赠/加送**（如积分兑里程加赠50%、积分抵现再送红包/立减金）、额外多赚积分（双倍/10倍积分、达标赠里程）、极低象征积分撬动高补贴（如6积分兑乘车券享10笔返现）或明确即将过期清零提醒（里程/积分到期提醒），必须保留判 true。",
            "【仅排除以下非目标内容】验证码、取件码、普通账单/消费/转账/还款/开通约定还款提醒、临时或固定额度提升通知/邀请、一切推销办新卡或升级白金卡（哪怕附赠“办卡领50元立减金/免年费”也一律排除）、仅利息/手续费打折仍需付费的分期/透支转账/借贷推销、保险推销（如苏惠保/车险）、纯理财/基金广告、纯“已成功报名”回执、已经自动入账且无需用户再领取/兑换/防过期的返现通知、缺少具体银行/航司官方署名的“积分即将清除/积分到期换购商品”钓鱼诈骗短信（如【品兑好货】【用户通知】等诱导点击陌生短链），以及非上述四类机构的酒店/票务/铁路/普通商品/运营商/快递广告（如希尔顿荣誉客会、淘票票、12306、中国电信等，除非由银行/卡组织/支付平台/航司直接发起）。中奖或达标后需要用户主动登录 App/点击链接领取或限时兑换的奖励，不属于自动入账，必须收录！",
            "【区分活动与奖励】判断标准只有一个——领奖/享权益前是否还需要去完成消费或任务：凡是要求“先去累计消费满X元/满X笔/消费达标/指定日消费后返现、加赠积分或抽奖”的一律填 campaign，且 targetValue 填门槛数值（如 20000），满X元单位必须是 cny；凡是“已经达标/已满足活动条件，现在直接点击领券/抢兑/查看权益”（如“您已满足运通超然5万/12万档条件，点击领券”“一拍一Pay已达标点击查看”“农行无限次贵宾厅已达标”“兴业券码”“里程即将到期兑换提醒”）或“直接点击领取/立减/抽奖”无需再去刷卡累计的，一律填 reward。",
            "【活动周期与进度单位】仅当原文明确写明长期多期循环（如“每月”“月月刷”“月月达标”“每周四”“每日”）时才填 monthly/weekly/daily；若原文只针对单个具体月份或当月（如“8月查看账单”“12月消费满100元”“本月已达标次月可抽”），一律填 one_time 并把 expireTime 设为该月月底。若原文未写具体消费金额或笔数门槛，progressUnit 必须填 checklist 且 targetValue 填 0；查看账单/打卡/笔数类目标填 count 或 checklist，严禁把 1 次操作填成 cny。",
            "【归属思考】根据全文语义判断权益真正的出资/发起机构并填为标准机构名（issuerName），地方分行统一归并至总行（如“深圳农行”填“中国农业银行”）。特别注意：在微信转发的小程序卡片或银行 App 截图中，卡片底部的机构署名与图标（例如底部署名“中国农业银行”，即使标题开头写了“京东支付内购惠”）才是真正发起活动的机构（中国农业银行/银行），不要误归为标题中提到的支付渠道。大类严格四选一：① 商业银行发起的活动归“银行”（包括该银行针对旗下运通/Visa卡或京东支付/支付宝等渠道发起的活动，如农行发起的京东支付满5000返20仍归“中国农业银行/银行”）；② 美国运通/Visa/万事达/JCB/中国银联等卡组织自身官方发起的活动单列归“卡组织”（如【美国运通】一拍一PAY挑战赛归“美国运通/卡组织”）；③ 由支付渠道自身发起的活动（微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay/数字人民币等）归“支付平台”；④ 航空公司归“航司”。若由第三方权益商代发银行权益（如【龙腾出行】发给“农业银行Visa持卡人”的贵宾厅券码），归属为真正的出资银行（中国农业银行/银行）。",
            "【入口区分】URL 链接只放进 links，不要重复放进 codesAndPassphrases；links 和 codesAndPassphrases 必须逐字来自原文或 OCR，严禁编造 example.com 等占位链接，严禁把银行英文 Logo（如 BANK OF CHINA）填进优惠码。"
        ]

        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("用户补充偏好：\(settings.userPreferencePrompt)")
        }
        if !excluded.isEmpty {
            lines.append("用户明确不看的关键字：\(excluded)。")
        }
        if !feedbackExamples.isEmpty {
            let formatted = feedbackExamples.prefix(2).map { $0.formattedLine() }.joined(separator: "\n")
            lines.append("用户历史相似纠错参考（优先尊重用户口径）：\n\(formatted)")
        }
        if let hint = userHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("本次重新分析的用户特别提示：\(hint)")
        }
        lines.append("全程使用简体中文输出。")
        return lines.joined(separator: "\n")
    }

    /// Builds the Gemini REST endpoint URL without embedding the API key in the query string.
    public static func buildGeminiEndpointURL(baseURL: String, model: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/v1beta/models/\(model):generateContent")
    }

    /// Truncates long OCR transcripts while preserving both the head (titles/issuer) and tail (deadlines/signatures),
    /// preventing long promotional posters from overflowing the 8,192-token on-device context window.
    public static func truncateOCRText(_ ocrText: String, maxChars: Int) -> String {
        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxChars > 0, trimmed.count > maxChars else { return trimmed }
        let marker = "\n…[中间内容已省略]…\n"
        let budget = max(0, maxChars - marker.count)
        let headCount = Int(Double(budget) * 0.65)
        let tailCount = max(0, budget - headCount)
        let head = trimmed.prefix(headCount)
        let tail = tailCount > 0 ? trimmed.suffix(tailCount) : ""
        return "\(head)\(marker)\(tail)"
    }

    private func buildPromptBody(input: DealAnalysisInput, ocrText: String, maxOCRChars: Int = 6000) -> String {
        var sections: [String] = []
        if !input.sender.isEmpty {
            sections.append("来源/发件人：\(input.sender)")
        }
        let grounding = IssuerRegistry.extractGroundingHints(sender: input.sender, text: input.text, ocrText: ocrText)
        if !grounding.isEmpty {
            sections.append("确定性前置解析线索（供核对机构与精确链接，勿编造）：\n\(grounding.formattedForPrompt())")
        }
        if !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("原始文本：\n\(input.text)")
        }
        let boundedOCR = Self.truncateOCRText(ocrText, maxChars: maxOCRChars)
        if !boundedOCR.isEmpty {
            sections.append("图片本地 OCR 识别文字（用于精确核对优惠码、链接和小字细节）：\n\(boundedOCR)")
        }
        return sections.joined(separator: "\n\n")
    }

    private func finalizeResult(
        isDeal: Bool,
        offerKindRaw: String,
        recurrenceRaw: String,
        recurrenceNote: String,
        progressUnitRaw: String,
        targetValue: Double,
        tiersSummary: [String],
        rewardDescription: String,
        payoutTiming: String,
        isCompletionNotice: Bool,
        completedCampaignHint: String,
        confidence: Double,
        reason: String,
        domainRaw: String,
        issuerRaw: String,
        title: String,
        benefitSummary: String,
        conditions: [String],
        startTimeRaw: String,
        expireTimeRaw: String,
        rawTimeText: String,
        codes: [String],
        links: [String],
        participationGuide: String,
        detectedQRCodes: [DetectedQRCode],
        input: DealAnalysisInput,
        ocrText: String,
        settings: AppSettings,
        providerName: String
    ) -> DealAnalysisResult {
        // Normalize known institution aliases & regional branches via open-world IssuerRegistry
        // while preserving unseen real institutions untouched.
        let modelDomain = DealDomain.fromModelOutput(domainRaw) ?? .bank
        let cleanedIssuer = issuerRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = IssuerRegistry.resolve(rawIssuer: cleanedIssuer, modelDomain: modelDomain)
        let resolvedDomain = resolved.domain
        let normalizedIssuer = resolved.issuerName

        var effectiveIsDeal = isDeal
        var effectiveReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)

        // Reject anonymous/generic issuer placeholders (common in phishing "积分清零" SMS without a real bank/airline signature).
        if effectiveIsDeal && Self.isGenericOrSuspiciousIssuer(cleanedIssuer) {
            effectiveIsDeal = false
            effectiveReason = "缺少明确的目标机构署名，已拦截疑似非官方或钓鱼短信"
        }

        // Prevent retail/pharmacy/delivery SMS (e.g., 【京东买药】【美团外卖】【抖音商城】) from being hallucinated as a payment platform.
        let combinedSourceForGuard = "\(input.text)\n\(ocrText)"
        if effectiveIsDeal && resolvedDomain == .payment && Self.isUnbackedRetailPaymentAttribution(issuer: normalizedIssuer, sourceText: combinedSourceForGuard) {
            effectiveIsDeal = false
            effectiveReason = "原文为普通零售/商品促销而非支付渠道优惠"
        }

        // Reject routine points-burn promos (e.g. "积分抵现/积分抵扣", "4800积分兑大米") that offer no net incremental subsidy.
        if effectiveIsDeal && Self.isRoutinePointsBurnPromo(sourceText: combinedSourceForGuard) {
            effectiveIsDeal = false
            effectiveReason = "常规消耗自有积分抵现或兑换普通商品，无额外净增量补贴"
        }

        // Enforce domain scope configured by the user.
        if effectiveIsDeal && !settings.enabledDomains.contains(resolvedDomain) {
            effectiveIsDeal = false
            effectiveReason = "所属类别「\(resolvedDomain.displayName)」当前未开启关注"
        }

        let normalizedLinks = links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains(".") && !Self.isPlaceholderURL($0) }
        let linkSet = Set(normalizedLinks.map { $0.lowercased() })

        var rawEntries: [ActionEntry] = []
        for code in codes.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
            let lowered = code.lowercased()
            // Prevent URLs, URL path fragments, or OCR English brand logos (e.g., "BAXK OF CHEXA") from becoming coupon codes.
            if lowered.hasPrefix("http://")
                || lowered.hasPrefix("https://")
                || linkSet.contains(lowered)
                || normalizedLinks.contains(where: { $0.lowercased().contains(lowered) })
                || Self.isLikelyBrandOrNoiseCode(code) {
                continue
            }
            let isPassphrase = code.contains("#") || code.contains("￥") || code.contains("¥") || code.count > 16
            rawEntries.append(ActionEntry(
                kind: isPassphrase ? .passphrase : .couponCode,
                label: isPassphrase ? "口令" : "优惠码",
                value: code
            ))
        }
        for link in normalizedLinks {
            rawEntries.append(ActionEntry(
                kind: .link,
                label: "活动链接",
                value: link
            ))
        }

        // Surface embedded QR codes and poster/instruction images directly inside Redemption Entries.
        var imagesCoveredByQR = Set<String>()
        for qr in detectedQRCodes {
            imagesCoveredByQR.insert(qr.imagePath)
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "海报二维码",
                value: qr.payload,
                isShortURL: DeduplicationService.isShortURL(qr.payload),
                verifiedInSource: true,
                imagePath: qr.imagePath
            ))
        }
        for imageURL in input.imageURLs where !imagesCoveredByQR.contains(imageURL.path) {
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "活动海报 / 扫码图",
                value: "",
                isShortURL: false,
                verifiedInSource: true,
                imagePath: imageURL.path
            ))
        }

        let cleanedGuide = participationGuide.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedGuide.isEmpty {
            rawEntries.append(ActionEntry(
                kind: .steps,
                label: "参与方式",
                value: cleanedGuide
            ))
        }

        var verification = DeduplicationService.verifyActionEntries(rawEntries, sourceText: input.text, ocrText: ocrText)
        // On screenshot/image imports with no real URL in text/OCR, drop hallucinated unverified links outright.
        if !input.imageURLs.isEmpty {
            let filtered = verification.entries.filter { entry in
                if entry.kind == .link && !entry.verifiedInSource {
                    return false
                }
                return true
            }
            let stillHasUnverified = filtered.contains { ($0.kind == .link || $0.kind == .couponCode || $0.kind == .passphrase) && !$0.verifiedInSource }
            verification = (filtered, stillHasUnverified)
        }
        let combinedSource = "\(input.text)\n\(ocrText)"
        let sourceHasExplicitTime = Self.containsExplicitTimeExpression(in: combinedSource)
        let sourceHasDeadlineCue = input.imageURLs.isEmpty
            ? sourceHasExplicitTime
            : Self.containsExplicitDeadlineOrMonthCue(in: combinedSource)
        var parsedStart = sourceHasExplicitTime ? Self.parseDateString(startTimeRaw) : nil
        let parsedExpire = sourceHasDeadlineCue ? Self.parseDateString(expireTimeRaw) : nil
        // Never display a start time equal to or after the expiration time (common 3B artifact on "12月31日前").
        if let start = parsedStart, let expire = parsedExpire, start >= expire {
            parsedStart = nil
        }
        let effectiveRawTime = sourceHasDeadlineCue ? rawTimeText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let clampedConfidence = min(1.0, max(0.0, confidence))
        let needsReview = effectiveIsDeal && (
            clampedConfidence < 0.72
            || verification.hasUnverifiedCodeOrLink
            || (parsedExpire == nil && verification.entries.isEmpty)
        )

        var resolvedOfferKind = OfferKind.fromModelOutput(offerKindRaw)
        let parsedTiers = Self.parseTiers(from: tiersSummary)
        let hasDirectRedeemCode = verification.entries.contains { $0.kind == .couponCode || $0.kind == .passphrase }
        if effectiveIsDeal && resolvedOfferKind == .campaign {
            if Self.shouldNormalizeCampaignToReward(
                sourceText: combinedSource,
                hasDirectRedeemCode: hasDirectRedeemCode,
                isCompletionNotice: isCompletionNotice,
                targetValue: max(0, targetValue),
                tiersCount: parsedTiers.count
            ) {
                resolvedOfferKind = .reward
            }
        } else if effectiveIsDeal && resolvedOfferKind == .reward && !hasDirectRedeemCode && !isCompletionNotice {
            // Promote enrollment-gated spend-progression screenshots (e.g. "消费进阶" + "点击报名") to Campaign.
            let isSpendEnrollmentCampaign = combinedSource.contains("报名")
                && (combinedSource.contains("消费进阶") || combinedSource.contains("累计消费") || combinedSource.contains("消费达标") || combinedSource.contains("刷卡达标"))
            if isSpendEnrollmentCampaign {
                resolvedOfferKind = .campaign
            }
        }

        let campaignDetails: CampaignDetails?
        if effectiveIsDeal && resolvedOfferKind == .campaign {
            var recurrence = CampaignRecurrence.fromModelOutput(recurrenceRaw)
            let hasExplicitRecurringCue = combinedSource.contains("每月")
                || combinedSource.contains("月月")
                || combinedSource.contains("每周")
                || combinedSource.contains("每日")
                || combinedSource.contains("每天")
                || combinedSource.contains("每期")
                || combinedSource.contains("每周")
            let hasSingleMonthCue = combinedSource.contains("本月")
                || combinedSource.contains("当月")
                || combinedSource.range(of: #"(?<!每)\d{1,2}月(?!底前.*每月)"#, options: .regularExpression) != nil
            if recurrence == .monthly && !hasExplicitRecurringCue && hasSingleMonthCue {
                recurrence = .oneTime
            }

            var unit = ProgressUnit.fromModelOutput(progressUnitRaw)
            let cleanTarget = max(0, targetValue)
            let effectiveTarget = cleanTarget > 0 ? cleanTarget : (parsedTiers.map(\.targetValue).max() ?? 0)
            // Detect mileage/points accumulation targets (e.g., "刷卡累计1500里程获赠500里程") so they show as miles/points rather than ¥.
            let isMilesOrPointsTarget = combinedSource.range(
                of: #"(累计|满|达|刷卡)\s*\d[\d,\.]*\s*(里程|积分|积点)"#,
                options: .regularExpression
            ) != nil
            let hasMoneySpendTarget = combinedSource.range(
                of: #"(累计|消费|单笔|实付)?\s*(满|达)\s*\d[\d,\.]*\s*(万|千)?\s*(元|美元|USD)"#,
                options: .regularExpression
            ) != nil
            if effectiveTarget > 0 && isMilesOrPointsTarget && !hasMoneySpendTarget {
                unit = .points
            }
            // Sanity correction: bank spend targets like 1500 / 5000 / 30000 are currency amounts, not transaction counts.
            if unit == .count && effectiveTarget >= 200 {
                unit = .cny
            }
            // Sanity correction: small action/bill-view counts (e.g., target=1 for "查看账单") are counts, not ¥1.
            let hasSmallMoneyCue = combinedSource.range(of: #"(满|达|实付|消费)\s*[1-5](\.\d+)?\s*元|[1-5]元购"#, options: .regularExpression) != nil
            let hasActionCountCue = combinedSource.contains("查看账单")
                || combinedSource.contains("打卡")
                || combinedSource.contains("签到")
                || combinedSource.contains("登录")
                || combinedSource.range(of: #"\d+\s*[笔次]"#, options: .regularExpression) != nil
            if unit == .cny && effectiveTarget > 0 && effectiveTarget <= 5 && hasActionCountCue && !hasSmallMoneyCue {
                unit = .count
            }
            // Campaigns with no numeric threshold should display as checklist rather than "¥0 / ¥0".
            let resolvedUnit: ProgressUnit
            if effectiveTarget <= 0 && parsedTiers.isEmpty && (unit == .cny || unit == .usd) {
                resolvedUnit = .checklist
            } else if effectiveTarget > 0 && unit == .checklist {
                resolvedUnit = .cny
            } else {
                resolvedUnit = unit
            }

            let cleanedReward = rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            let initialStage: CampaignStage = (combinedSource.contains("报名") && !isCompletionNotice) ? .pendingEnrollment : .inProgress

            campaignDetails = CampaignDetails(
                recurrence: recurrence,
                recurrenceNote: recurrence == .oneTime ? "" : recurrenceNote.trimmingCharacters(in: .whitespacesAndNewlines),
                stage: initialStage,
                progressUnit: resolvedUnit,
                currentValue: 0,
                targetValue: effectiveTarget,
                tiers: parsedTiers,
                rewardDescription: cleanedReward.isEmpty ? benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedReward,
                payoutTiming: payoutTiming.trimmingCharacters(in: .whitespacesAndNewlines),
                periodKey: recurrence.currentPeriodKey(date: input.receivedAt)
            )
        } else {
            campaignDetails = nil
        }

        return DealAnalysisResult(
            isDeal: effectiveIsDeal,
            offerKind: resolvedOfferKind,
            campaignDetails: campaignDetails,
            isCompletionNotice: isCompletionNotice,
            completedCampaignHint: completedCampaignHint.trimmingCharacters(in: .whitespacesAndNewlines),
            confidence: clampedConfidence,
            reason: effectiveReason,
            issuerName: normalizedIssuer,
            domain: resolvedDomain,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            benefitSummary: benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines),
            conditions: conditions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            startTime: parsedStart,
            expireTime: parsedExpire,
            rawTimeText: effectiveRawTime,
            actionEntries: verification.entries,
            needsReview: needsReview,
            ocrText: ocrText,
            providerName: providerName
        )
    }

    /// Parses screenshot(s) or pasted text from a Bank/Payment/Airline App to extract current campaign progress.
    public func analyzeProgressUpdate(
        campaign: DealItem,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        let ocrText = await VisionOCRService.recognizeText(from: imageURLs)
        let unit = campaign.campaign?.progressUnit ?? .cny
        let targetHint = campaign.campaign?.effectiveTarget ?? 0

        let instructions = """
        你是一个信用卡/银行/航司活动进度解析助手。
        当前正在追踪的活动：\(campaign.issuerName) · \(campaign.title)
        活动单位：\(unit.displayName)，已知目标值：\(targetHint > 0 ? unit.format(targetHint) : "未注明")。
        请根据用户粘贴的文本或银行 App 进度页面截图（及 OCR 文字），准确提取：
        1. currentValue：当前已经累计完成的金额或笔数（纯数字，如 12450 或 2；未明确出现填 -1）。
        2. targetValue：页面上显示的达标目标数值（纯数字；未出现填 -1）。
        3. isCompleted：页面是否已明确显示“已达标”“已完成”“可领奖”或当前值 >= 目标值。
        4. summaryNote：一句简洁中文总结。
        """

        var promptParts: [String] = []
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            promptParts.append("粘贴文本：\n\(text)")
        }
        if !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            promptParts.append("截图 OCR 识别文字：\n\(ocrText)")
        }
        let promptBody = promptParts.isEmpty ? "请直接读取截图中的活动进度数值与达标状态。" : promptParts.joined(separator: "\n\n")

        switch settings.aiEngineMode {
        case .appleOnDevice, .applePCC:
            let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            guard model.isAvailable else {
                throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用"])
            }
            let session = LanguageModelSession(model: model, instructions: instructions)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)
            let extracted: AFMProgressExtraction
            if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), let firstImage = imageURLs.first {
                extracted = try await session.respond(generating: AFMProgressExtraction.self, options: options) {
                    promptBody
                    Attachment(imageURL: firstImage)
                }.content
            } else {
                extracted = try await session.respond(to: promptBody, generating: AFMProgressExtraction.self, options: options).content
            }
            return ProgressUpdateResult(
                currentValue: extracted.currentValue >= 0 ? extracted.currentValue : nil,
                targetValue: extracted.targetValue > 0 ? extracted.targetValue : nil,
                isCompleted: extracted.isCompleted,
                summaryNote: extracted.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines),
                ocrText: ocrText
            )

        case .cloudAPI:
            let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
            if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
                throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先配置云端 API Key"])
            }
            let jsonPrompt = """
            \(instructions)
            严格只返回合法 JSON：{"currentValue": 数字或null, "targetValue": 数字或null, "isCompleted": true/false, "summaryNote": "简短总结"}
            """
            let raw = try await invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: jsonPrompt,
                userText: promptBody,
                imageURLs: imageURLs,
                maxTokens: 256
            )
            let payload = try decodeJSONWithQuoteRepair(CloudProgressPayload.self, from: raw)
            return ProgressUpdateResult(
                currentValue: payload.currentValue.flatMap { $0 >= 0 ? $0 : nil },
                targetValue: payload.targetValue.flatMap { $0 > 0 ? $0 : nil },
                isCompleted: payload.isCompleted ?? false,
                summaryNote: payload.summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                ocrText: ocrText
            )
        }
    }

    /// Rejects routine points-burn marketing (e.g., "积分抵现金/积分抵扣", "4800积分兑大米/牙膏") that asks the user
    /// to spend their own points without extra bank subsidy, while preserving bonus-point campaigns, expiry alerts,
    /// symbolic-cost rebates (e.g., "6积分兑乘车券享返现"), and premium travel/health perks.
    public static func isRoutinePointsBurnPromo(sourceText: String) -> Bool {
        let hasNetPositiveOrUrgentCue = sourceText.range(
            of: #"(加赠|加送|额外送|额外赠|再送|再赠|多送|额外返|双倍积分|多倍积分|\d+倍积分|赠\d*里程|送里程|即将到期|到期提醒|零点到期|满\d+元?立减|立减金|刷卡金|返现|免费兑换|贵宾厅|接送机|体检|洁牙|洗牙|机票优惠券)"#,
            options: .regularExpression
        ) != nil
        if hasNetPositiveOrUrgentCue {
            return false
        }

        // 1. Standard points-for-cash offset promos ("积分抵现", "积分抵现金", "积分抵扣", "积分当钱花").
        let isPointsOffset = sourceText.range(
            of: #"(积分抵现金|积分抵现|积分抵扣|积分当钱花|1000积分抵1元)"#,
            options: .regularExpression
        ) != nil
        if isPointsOffset {
            return true
        }

        // 2. High-points mall exchange for everyday groceries/goods (e.g., "4800积分兑大米/牙膏").
        let isHighPointsGoodsExchange = sourceText.range(
            of: #"\d{3,}\s*积分\s*(?:可)?兑(?:换)?[^\n]{0,20}(大米|牙膏|纸巾|洗衣液|食用油|粮油|日用)"#,
            options: .regularExpression
        ) != nil
        return isHighPointsGoodsExchange
    }

    /// Prevents retail/pharmacy/delivery ads (e.g. 【京东买药】【抖音商城】【美团外卖】) from being misattributed to
    /// an affiliated payment channel (京东支付/抖音支付/美团支付) when the message contains no payment-channel mention.
    public static func isUnbackedRetailPaymentAttribution(issuer: String, sourceText: String) -> Bool {
        let retailPaymentChannels = ["京东支付", "美团支付", "抖音支付"]
        guard retailPaymentChannels.contains(issuer) else { return false }
        if sourceText.contains(issuer) { return false }
        let hasPaymentContext = sourceText.range(
            of: #"(支付|付款|买单|立减金|刷卡金|银行卡|信用卡|借记卡|绑卡|收银台)"#,
            options: .regularExpression
        ) != nil
        return !hasPaymentContext
    }

    /// Rejects missing or generic non-institution issuer names typical of fake "积分清零" phishing SMS.
    public static func isGenericOrSuspiciousIssuer(_ rawIssuer: String) -> Bool {
        let compact = rawIssuer
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard !compact.isEmpty else { return true }
        let blocked: Set<String> = [
            "银行", "信用卡", "卡组织", "支付平台", "航司", "航空公司",
            "用户通知", "系统通知", "扣除提示", "余额变动", "积分通知",
            "品兑好货", "积分商城", "未知", "未知机构", "未注明机构", "其他"
        ]
        return blocked.contains(compact)
    }

    /// Deterministic guard correcting small-model (3B) over-classification of instant vouchers/earned perks as campaigns.
    public static func shouldNormalizeCampaignToReward(
        sourceText: String,
        hasDirectRedeemCode: Bool,
        isCompletionNotice: Bool,
        targetValue: Double,
        tiersCount: Int
    ) -> Bool {
        // 1. Any message delivering a concrete coupon code / passphrase is directly redeemable.
        if hasDirectRedeemCode {
            return true
        }

        // 2. Check whether the text asks the user to complete a future spend/enrollment task.
        let requiresFutureTask = sourceText.range(
            of: #"(报名后|点击.*报名|消费进阶|累计消费满|消费满\s*\d+|单笔满\s*\d+|满\s*\d+.*返|满\s*\d+.*减|达标后|笔笔返|每[周月日]消费|每周[一二三四五六日天]|月月刷|月月达标|挑战赛|缴存即可)"#,
            options: .regularExpression
        ) != nil

        // 3. Already-earned / delivered / expiring perks and instant one-click redemptions -> Reward.
        let alreadyEarnedOrInstant = isCompletionNotice || sourceText.range(
            of: #"(已达标|已满足.*条件|优惠券到账|已到账|可享无限次|尚未使用|待领取|待使用|里程将在.*到期|积分.*到期|1分起购|0元购|老客回馈.*红包|积分兑|积分抵现|积分抵扣)"#,
            options: .regularExpression
        ) != nil
        if alreadyEarnedOrInstant && !requiresFutureTask {
            return true
        }

        // 4. Zero-threshold, non-tiered items without any enrollment/spend/recurring cues are instant rewards.
        if targetValue <= 0 && tiersCount == 0 && !requiresFutureTask && !sourceText.contains("报名") {
            return true
        }

        return false
    }

    public static func parseTiers(from rawList: [String]) -> [CampaignTier] {
        var tiers: [CampaignTier] = []
        for raw in rawList {
            let normalized = raw.replacingOccurrences(of: "：", with: ":")
            let parts = normalized.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let numStr = String(parts[0]).replacingOccurrences(of: ",", with: "")
                .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
                .joined()
            if let value = Double(numStr), value > 0 {
                let reward = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !reward.isEmpty {
                    tiers.append(CampaignTier(targetValue: value, rewardDescription: reward))
                }
            }
        }
        return tiers.sorted { $0.targetValue < $1.targetValue }
    }

    public static func isPlaceholderURL(_ raw: String) -> Bool {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let placeholderHosts = ["example.com", "example.org", "example.net", "your-link.com", "placeholder.com", "xxx.com"]
        return placeholderHosts.contains { low.contains($0) }
    }

    /// Rejects OCR brand logo phrases (e.g., "BAXK OF CHEXA") and plain Chinese discount prose (e.g., "返20元")
    /// that small multimodal models occasionally misclassify as coupon codes.
    public static func isLikelyBrandOrNoiseCode(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPassphraseSymbol = trimmed.contains("#") || trimmed.contains("￥") || trimmed.contains("¥")
        if hasPassphraseSymbol {
            return false
        }
        // Plain Chinese benefit phrases like "返20元" or "立减5元" are not coupon codes.
        let hasChinese = trimmed.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        if hasChinese {
            return true
        }
        if trimmed.contains(" ") {
            let hasDigit = trimmed.rangeOfCharacter(from: .decimalDigits) != nil
            if !hasDigit {
                let stripped = trimmed.replacingOccurrences(of: " ", with: "")
                let asciiLetters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
                if !stripped.isEmpty && stripped.unicodeScalars.allSatisfy({ asciiLetters.contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    /// Checks whether screenshot OCR text actually states a deadline or active month (not merely a bare message header
    /// publish timestamp like "2026/12/10 20:10" or phone status-bar clock "20:47").
    public static func containsExplicitDeadlineOrMonthCue(in text: String) -> Bool {
        let pattern = #"(\d{1,2}[-~至到]\d{1,2}月|\d{1,2}月\d{1,2}[日号]|(至|到|截止|[-~])\s*\d{1,2}\.\d{1,2}|\d{4}\.\d{1,2}\.\d{1,2}|[（(]\d{1,2}月[）)]|(?<!每)\d{1,2}月(底|份|内|通过|消费|活动|截止|有效|前)|有效期|截止|前[可领下兑报名]|内有效|本月|月底|今日|今晚|明天|明日|周[一二三四五六日天]|星期[一二三四五六日天]|\d+天内|\d+小时内)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Checks whether the raw source text actually mentions a date, deadline, or relative time cue,
    /// preventing small on-device models from echoing the anchor timestamp as a fake expiration date.
    public static func containsExplicitTimeExpression(in text: String) -> Bool {
        let pattern = #"(\d{4}[-/\.年]\d{1,2}|\d{1,2}[-~至到]\d{1,2}月|\d{1,2}月\d{1,2}[日号]|(至|到|截止|[-~])\s*\d{1,2}\.\d{1,2}|(?<!每)\d{1,2}月(底|份|内|通过|消费|活动|截止|有效|前)|有效期为?\d{1,2}月|\d{1,2}:\d{2}|今天|今日|今晚|明天|明日|明晚|后天|本周|本周末|本月|月底|下周|下月|周[一二三四五六日天]|星期[一二三四五六日天]|截止|有效期|有效|前[可领下兑]|内有效|\d+天内|\d+小时内)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    public static func parseDateString(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return date }

        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy/MM/dd HH:mm",
            "yyyy.MM.dd HH:mm",
            "yyyy-MM-dd",
            "yyyy/MM/dd",
            "yyyy.MM.dd"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                if format == "yyyy-MM-dd" || format == "yyyy/MM/dd" || format == "yyyy.MM.dd" {
                    return Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: date) ?? date
                }
                return date
            }
        }
        return nil
    }

    private func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private func decodeJSONWithQuoteRepair<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        let cleaned = extractJSONObject(from: raw)
        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "API 返回了无效的 UTF-8 内容"])
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let repaired = Self.repairUnescapedQuotesInJSON(cleaned)
            guard repaired != cleaned, let repairedData = repaired.data(using: .utf8) else {
                throw error
            }
            return try JSONDecoder().decode(type, from: repairedData)
        }
    }

    /// Escapes unescaped ASCII double quotes that LLMs occasionally emit inside JSON string values
    /// (for example when rewriting Chinese quotes “我的” into `"我的"` inside `"participationGuide"`).
    public static func repairUnescapedQuotesInJSON(_ json: String) -> String {
        let chars = Array(json)
        let count = chars.count
        var output = String()
        output.reserveCapacity(count + 16)

        enum Container { case object, array }
        var stack: [Container] = []
        var expectingKey = false
        var inString = false
        var currentStringIsKey = false
        var escaped = false

        func nextNonWhitespaceIndex(after idx: Int) -> Int? {
            var j = idx + 1
            while j < count {
                let ch = chars[j]
                if ch != " " && ch != "\t" && ch != "\r" && ch != "\n" {
                    return j
                }
                j += 1
            }
            return nil
        }

        func isValidJSONValueStart(_ ch: Character) -> Bool {
            ch == "\"" || ch == "{" || ch == "[" || ch == "-" || ch == "t" || ch == "f" || ch == "n" || (ch >= "0" && ch <= "9")
        }

        for i in 0..<count {
            let ch = chars[i]
            if inString {
                if escaped {
                    output.append(ch)
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    output.append(ch)
                    escaped = true
                    continue
                }
                if ch == "\n" {
                    output.append("\\n")
                    continue
                }
                if ch == "\r" {
                    continue
                }
                if ch == "\"" {
                    var isClosingQuote = false
                    if let nextIdx = nextNonWhitespaceIndex(after: i) {
                        let nextCh = chars[nextIdx]
                        if currentStringIsKey {
                            isClosingQuote = (nextCh == ":")
                        } else if nextCh == "}" || nextCh == "]" {
                            isClosingQuote = true
                        } else if nextCh == "," {
                            if let afterCommaIdx = nextNonWhitespaceIndex(after: nextIdx) {
                                let afterCommaCh = chars[afterCommaIdx]
                                if stack.last == .object {
                                    isClosingQuote = (afterCommaCh == "\"")
                                } else {
                                    isClosingQuote = isValidJSONValueStart(afterCommaCh)
                                }
                            }
                        }
                    } else {
                        isClosingQuote = true
                    }

                    if isClosingQuote {
                        output.append(ch)
                        inString = false
                        currentStringIsKey = false
                    } else {
                        output.append("\\\"")
                    }
                } else {
                    output.append(ch)
                }
            } else {
                output.append(ch)
                switch ch {
                case "{":
                    stack.append(.object)
                    expectingKey = true
                case "[":
                    stack.append(.array)
                    expectingKey = false
                case "}", "]":
                    _ = stack.popLast()
                    expectingKey = false
                case ":":
                    expectingKey = false
                case ",":
                    expectingKey = (stack.last == .object)
                case "\"":
                    inString = true
                    currentStringIsKey = expectingKey
                    expectingKey = false
                default:
                    break
                }
            }
        }
        return output
    }

    /// Retries transient API timeouts, 429/5xx HTTP failures, and malformed JSON responses with exponential backoff.
    private func withRetry<T>(
        maxAttempts: Int = 3,
        baseDelayNanoseconds: UInt64 = 800_000_000,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await operation()
            } catch {
                lastError = error
                if attempt == attempts || !shouldRetry(error) {
                    throw error
                }
                let delay = baseDelayNanoseconds * UInt64(1 << (attempt - 1))
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        throw lastError ?? NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "未知重试错误"])
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        // Do not retry auth/config errors (400/401/403/404).
        if nsError.domain == "DealRadar.AI", [400, 401, 403, 404, 501, 503].contains(nsError.code) {
            return nsError.code == 503
        }
        return true
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let bodySnippet = String(data: data, encoding: .utf8)?.prefix(240) ?? ""
            let hint: String
            switch http.statusCode {
            case 401, 403: hint = "API Key 无效或无权限（HTTP \(http.statusCode)）"
            case 429: hint = "API 请求频率或额度超限（HTTP 429）"
            default: hint = "API 请求失败（HTTP \(http.statusCode)）：\(bodySnippet)"
            }
            throw NSError(domain: "DealRadar.AI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: hint])
        }
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "gif": "image/gif"
        default: "image/png"
        }
    }
}
