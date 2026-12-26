import DealRadarCore
import Foundation

/// Output of the single-forward joint pre-gate (`hasOffer`, `hasFact`, `isSpam`, `isGimmick`)
/// served via oMLX `/v1/decisions`.
public struct JointGateDecision: Equatable, Sendable {
    public let hasOffer: Bool
    public let offerProbability: Double
    public let hasFact: Bool
    public let factProbability: Double
    public let isSpam: Bool
    public let spamProbability: Double
    public let isGimmick: Bool
    public let gimmickProbability: Double

    public init(
        hasOffer: Bool,
        offerProbability: Double,
        hasFact: Bool,
        factProbability: Double,
        isSpam: Bool = false,
        spamProbability: Double = 0.0,
        isGimmick: Bool = false,
        gimmickProbability: Double = 0.0
    ) {
        self.hasOffer = hasOffer
        self.offerProbability = offerProbability
        self.hasFact = hasFact
        self.factProbability = factProbability
        self.isSpam = isSpam
        self.spamProbability = spamProbability
        self.isGimmick = isGimmick
        self.gimmickProbability = gimmickProbability
    }
}

/// High-recall joint pre-gate (`POST /v1/decisions` on `d3-flash-oQ4e`, Apache-2.0).
/// Evaluates `hasOffer`, `hasFact`, `isSpam`, and `isGimmick` in a single forward pass before
/// invoking `Qwen3.5-4B-8bit` extraction. High-confidence spam (`>= 0.85`) or extreme gimmick/lottery
/// offers (`>= 0.85`) suppress `hasOffer` while never suppressing personal receipt `hasFact`.
public enum JointGateCodec {
    public static let defaultOfferThreshold: Double = 0.50
    public static let defaultFactThreshold: Double = 0.50
    public static let defaultSpamThreshold: Double = 0.85
    public static let defaultGimmickThreshold: Double = 0.85

    public static let hasOfferInstructions = """
    判断该消息是否包含至少一个明确的、具有正向收益的新优惠/活动机会（例如报名返现、消费满减/立减、定时抢券、积分/里程加赠兑换、或办卡首刷送明确立减金/赠品）。\
    规则：若前半段是回执/消费/验证码而后半段附带新活动，填 true；\
    纯个人报名/达标/发券/核销回执、普通刷卡/账单/验证码/快递、模糊未写金额的年费优惠、\
    仍需付费的账单分期手续费打折、群聊普通闲聊提问、以及需要跨不同发言人拼凑才能成立的片段，均填 false。
    """

    public static let hasFactInstructions = """
    作为高召回前置闸门，判断该消息是否包含「个人活动/权益事实」或「微信群活动经验反馈」。\
    宁可误放复核，绝不漏判：包含本人报名状态/失败（含“您已报名”“未成功报名”“报名失败”）、\
    本人达标状态/未达标/资格取消、具体活动累计消费进度或距达标剩余缺口、\
    奖励预计发放/次月入账、待手动领取资格或领取失败、券码/立减金/刷卡金/返现已发放入账或撤销冲回、\
    航司里程或银行积分明确到期提醒（含具体即将到期数量和日期，如“有302里程将在2027-01-01到期”）、\
    权益/贵宾厅已实际核销扣减或剩余次数快照、或微信群他人转发回执/晒单到账/规则避坑经验，均填 true。\
    普通刷卡消费/入账/退款/账单提醒、月度里程账单通知、验证码、快递、12306出票、纯公开优惠宣传广告、\
    贵宾厅单纯预约确认或评价邀请、信用卡升级提额邀请、普通餐饮门店赠菜券、运营商宽带/流量推广、微信群闲聊提问，填 false。
    """

    public static let isSpamInstructions = """
    判断该内容是否属于骚扰营销或与银行/支付/航司真实权益无关的推广：包括网贷/借钱/分期手续费推销、\
    无额外立减或返现的纯免息分期、POS机/码牌/刷卡机/商户收单手续费推广、\
    无明确返现金额或比例的信用卡升级/提额邀请（若明确写明消费返现比例或金额如“升级白金卡享15%返现每月最高200元”属于真实优惠，填 false）、\
    宽带话费/流量套餐推销、普通电商卖货/生鲜水果打折、商场或餐厅门店普通广告、\
    闲鱼代订、卡商代充、拉人助力或微信群无关广告。若是填 true，正规银行/支付/航司真实活动或个人回执填 false。
    """

    public static let isGimmickInstructions = """
    判断该优惠是否属于「极度耍猴 / 低质噱头」活动：包括纯概率抽奖/盲盒/开运签（如“有机会抽8888元/抽黄金/瓜分奖金”且无明确保底>=5元金额）、\
    无保底的几毛至3元随机立减、1-3元极低面额凑单券、免费听歌/体验会员卡、\
    基金体验券、微信摇一摇随机券、或必须先付费买保险/高额息费才返券的套路。若属于这类耍猴噱头填 true；\
    明确满减、确定返现/刷卡金/立减金（>=5元）、明确保底>=5元的抽奖（如5-20元立减金）、0.01/1分购>=5元立减金、\
    明确多倍积分/积分抵现/里程加赠、银行存款资产达标送立减金、确定5折代金券或首刷礼填 false。
    """

    /// Evaluates `hasOffer`, `hasFact`, `isSpam`, and `isGimmick` in a single `/v1/decisions` forward pass.
    /// A `.refusal` on `hasOffer`/`hasFact` fails open (`1.0`), while `.refusal` on `isSpam`/`isGimmick`
    /// fails open (`0.0`) so refusals never silently drop real offers or personal receipts.
    public static func evaluate(
        source: SourceRecord,
        decisionTransport: any AIDecisionTransport,
        includeOfferQuestions: Bool = true,
        includeFactQuestion: Bool = true,
        offerThreshold: Double = defaultOfferThreshold,
        factThreshold: Double = defaultFactThreshold,
        spamThreshold: Double = defaultSpamThreshold,
        gimmickThreshold: Double = defaultGimmickThreshold
    ) async throws -> JointGateDecision {
        var questions: [AIDecisionQuestion] = []
        if includeOfferQuestions {
            questions.append(.predicate(name: "hasOffer", instructions: hasOfferInstructions))
        }
        if includeFactQuestion {
            questions.append(.predicate(name: "hasFact", instructions: hasFactInstructions))
        }
        if includeOfferQuestions {
            questions.append(.predicate(name: "isSpam", instructions: isSpamInstructions))
            questions.append(.predicate(name: "isGimmick", instructions: isGimmickInstructions))
        }
        guard !questions.isEmpty else {
            return JointGateDecision(hasOffer: false, offerProbability: 0, hasFact: false, factProbability: 0)
        }

        let req = AIDecisionRequest(
            input: OMLXClient.formatSourceInput(source),
            questions: questions
        )
        let resp = try await decisionTransport.decide(req)

        let offerProb: Double
        if includeOfferQuestions {
            switch resp.answers["hasOffer"] {
            case .predicate(_, let p):
                offerProb = p
            case .refusal:
                offerProb = 1.0
            default:
                throw OMLXClientError.decodeFailed("missing_joint_gate_answer:hasOffer")
            }
        } else {
            offerProb = 1.0
        }

        let factProb: Double
        if includeFactQuestion {
            switch resp.answers["hasFact"] {
            case .predicate(_, let p):
                factProb = p
            case .refusal:
                factProb = 1.0
            default:
                throw OMLXClientError.decodeFailed("missing_joint_gate_answer:hasFact")
            }
        } else {
            factProb = 0.0
        }

        let spamProb: Double
        if includeOfferQuestions, case .predicate(_, let p) = resp.answers["isSpam"] {
            spamProb = p
        } else {
            spamProb = 0.0
        }

        let gimmickProb: Double
        if includeOfferQuestions, case .predicate(_, let p) = resp.answers["isGimmick"] {
            gimmickProb = p
        } else {
            gimmickProb = 0.0
        }

        let isSpam = includeOfferQuestions && (spamProb >= spamThreshold)
        let isGimmick = includeOfferQuestions && (gimmickProb >= gimmickThreshold)
        let hasFact = includeFactQuestion && (factProb >= factThreshold)
        let hasOffer = includeOfferQuestions ? ((offerProb >= offerThreshold) && !isSpam && !isGimmick) : true

        return JointGateDecision(
            hasOffer: hasOffer,
            offerProbability: offerProb,
            hasFact: hasFact,
            factProbability: factProb,
            isSpam: isSpam,
            spamProbability: spamProb,
            isGimmick: isGimmick,
            gimmickProbability: gimmickProb
        )
    }
}
