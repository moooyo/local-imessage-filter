import DealRadarCore
import Foundation

/// Output of the single-forward joint pre-gate (`hasOffer` + `hasFact`) served via oMLX `/v1/decisions`.
public struct JointGateDecision: Equatable, Sendable {
    public let hasOffer: Bool
    public let offerProbability: Double
    public let hasFact: Bool
    public let factProbability: Double

    public init(
        hasOffer: Bool,
        offerProbability: Double,
        hasFact: Bool,
        factProbability: Double
    ) {
        self.hasOffer = hasOffer
        self.offerProbability = offerProbability
        self.hasFact = hasFact
        self.factProbability = factProbability
    }
}

/// High-recall joint pre-gate (`POST /v1/decisions` on `d3-flash-oQ4e`, Apache-2.0).
/// Evaluates `hasOffer` (DiscoverGate) and `hasFact` (FactGate) via the Decision API (14/14 offer recall,
/// 19/19 fact recall with 0/16 P0 FP, and 0/75 SMS noise FP) before invoking `Qwen3.5-4B-8bit` extraction.
public enum JointGateCodec {
    public static let defaultOfferThreshold: Double = 0.50
    public static let defaultFactThreshold: Double = 0.50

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
    奖励预计发放/次月入账、待手动领取资格或领取失败、券码/立减金/刷卡金/返现已发放或入账、\
    权益/贵宾厅已实际核销扣减或剩余次数快照、或微信群他人转发回执/晒单到账/规则避坑经验，均填 true。\
    普通刷卡消费/入账/退款/账单提醒、验证码、快递、12306出票、纯公开优惠宣传广告、\
    贵宾厅单纯预约确认或评价邀请、微信群闲聊提问，填 false。
    """

    /// Evaluates both `hasOffer` and `hasFact` in a single `/v1/decisions` forward pass.
    /// A `.refusal` on either predicate fails open (`true`, probability `1.0`) to preserve 100% recall.
    public static func evaluate(
        source: SourceRecord,
        decisionTransport: any AIDecisionTransport,
        offerThreshold: Double = defaultOfferThreshold,
        factThreshold: Double = defaultFactThreshold
    ) async throws -> JointGateDecision {
        let req = AIDecisionRequest(
            input: OMLXClient.formatSourceInput(source),
            questions: [
                .predicate(name: "hasOffer", instructions: hasOfferInstructions),
                .predicate(name: "hasFact", instructions: hasFactInstructions),
            ]
        )
        let resp = try await decisionTransport.decide(req)

        let offerProb: Double
        switch resp.answers["hasOffer"] {
        case .predicate(_, let p):
            offerProb = p
        case .refusal:
            offerProb = 1.0
        default:
            throw OMLXClientError.decodeFailed("missing_joint_gate_answer:hasOffer")
        }

        let factProb: Double
        switch resp.answers["hasFact"] {
        case .predicate(_, let p):
            factProb = p
        case .refusal:
            factProb = 1.0
        default:
            throw OMLXClientError.decodeFailed("missing_joint_gate_answer:hasFact")
        }

        return JointGateDecision(
            hasOffer: offerProb >= offerThreshold,
            offerProbability: offerProb,
            hasFact: factProb >= factThreshold,
            factProbability: factProb
        )
    }
}
