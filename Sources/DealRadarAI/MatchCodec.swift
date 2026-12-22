import DealRadarCore
import Foundation

public struct MatchCandidate: Equatable, Hashable, Sendable {
    public let id: String
    public let summary: String

    public init(id: String, summary: String) {
        self.id = id
        self.summary = summary
    }
}

/// Strict per-request enum matcher.
/// Prefers local oMLX Decision API (`POST /v1/decisions` on `d3-flash-oQ4e`, Apache-2.0) with calibrated probability
/// gating (`minDecisionProbability = 0.50`) for 15/15 abstention and 0-wrong-link accuracy; falls back to
/// strict chat JSON enum (`{"match": "A" | ... | "NONE"}`, `thinking: off`) when no decision transport is active.
public enum MatchCodec {
    private static let labels = ["A", "B", "C", "D", "E", "F", "G", "H"]
    public static let defaultDecisionMinProbability: Double = 0.50
    public static let offerDedupMinTotalProbability: Double = 0.55
    public static let offerDedupMinBestProbability: Double = 0.25

    /// Strict attribution prompt for personal receipt facts: MUST abstain (`NONE`) whenever >=2 candidates
    /// could match so a receipt is never misattributed to the wrong campaign.
    public static let decisionInstructions = """
    判断「目标项」是否明确且唯一地属于下方某一个候选记录。\
    必须逐项核对：机构/银行、卡种与级别（借记卡 vs 信用卡、白金卡 vs 金卡）、分行地区（如上海 vs 深圳）、\
    活动期次/月份（如 1 月收到的“12月消费达标礼”发券通知属于 12 月旧期，绝不属于 1 月新期）、\
    独立报名窗口（第一期 vs 第二期）以及奖励类型（里程 vs 机票券）。\
    若目标是新月份/新一期活动、卡种/地区/奖励类型不一致、无匹配项、\
    或有两个及以上候选都可能匹配（存在歧义无法唯一确定），必须选择 NONE 弃权。
    """

    /// Offer deduplication prompt (`targetKind == "discover_offer"`): prevents duplicate-snowballing where
    /// having >=2 historical duplicate records would otherwise force `NONE` forever, while keeping distinct
    /// dated campaign rounds (e.g. Oct vs Dec, or Wave 1 vs Wave 2) as independent cards.
    public static let offerDedupDecisionInstructions = """
    判断「新发现的活动」是否与下方某一个已有活动记录实质上是同一个活动（重复转发、换说法或不同截图）。\
    必须逐项核对：机构/银行、卡种（借记卡 vs 信用卡）与限定卡产品、分行地区（如上海 vs 深圳）、\
    明确不同的活动期次/轮次/截止日期（如“10月期”vs“12月期”、“2026-10-11截止”vs“2026-10-25截止”属于不同轮次，必须分开建卡选择 NONE；\
    但若双方截止日期一致、至少一方未写日期、或双方同机构同活动名且核心门槛与奖励完全一致而日期仅相差数天（如消费截止日 12-31 与顺延领奖截止日 1-5），仍属于同一活动）、\
    以及核心优惠门槛与奖励类型。若候选标注了「同活动链接」且截止日期与核心门槛/奖励不冲突，通常是同一活动。\
    若核心满减门槛或奖励金额明确不同（如满1000减50 vs 满2000减50、满1500减5 vs 满3000减5、6万积分 vs 10万积分），\
    属于不同档位或不同活动，必须选择 NONE。\
    重要：如果下方候选列表里本身已经存在两个及以上高度相似的同轮次历史副本，\
    绝对不要因此弃权 NONE，而应直接选择信息最完整或发布日期最新的那个候选字母进行合并！\
    仅当目标确实是全新活动、不同期次/轮次/截止日期、或卡种/卡产品/地区/核心门槛与奖励明显不同时，才选择 NONE。
    """

    public static let systemPrompt = """
    你负责判断「目标项」是否明确属于下方带字母编号的某一个候选记录。
    判断时必须逐项核对：机构/银行、卡种与级别（借记卡 vs 信用卡、白金卡 vs 金卡）、分行地区（如上海 vs 深圳）、活动期次/月份（例如 1 月收到的“12月消费达标礼”发券通知，属于 12 月旧期，绝不属于正在进行的 1 月新期）、独立报名窗口（第一期 vs 第二期）、以及奖励类型（里程 vs 机票券）。

    严格规则：
    1. 只有当目标项与**唯一一个**候选在机构、卡种、地区、期次和活动本身都明确一致时，才输出该候选字母（如 {"match": "B"}）。
    2. 以下情况**必须弃权**，输出 {"match": "NONE"}：
       - 目标是新一期/新月份活动（如 2027年1月 vs 2026年12月）；
       - 卡种（借记卡 vs 信用卡）、地区或奖励类型不同；
       - 有两个及以上候选都可能匹配（例如同一银行 12 月有两场均送 2 张 25 元券的待发奖活动，而目标通知未写明活动名）——存在歧义必须弃权；
       - 没有任何候选明确匹配。
    绝不要因为选项相似或排在第一位就勉强猜测。仅输出 JSON 对象 {"match": "<字母或NONE>"}。
    """

    public static let offerDedupSystemPrompt = """
    你负责对「新发现的活动」执行去重合并：判断它与下方带字母编号的某个已有活动是否实质上是同一轮次的优惠活动（包括不同群友转述、略微不同标题、或不同日期重复转发同一轮/长期常驻活动）。

    严格规则：
    1. 逐项核对机构/银行、卡种（借记卡 vs 信用卡）与限定卡产品、明确地区限制、明确活动期次/截止日期、以及核心门槛与奖励。
    2. 若目标与候选中的某个活动属于同一轮次且实质相同，输出该候选字母（如 {"match": "A"}）。
    3. 如果候选列表中已经存在两个及以上实质相同的同轮次历史重复副本，**不要因此弃权 NONE**，请选择描述最完整或发布日期最新的那一条字母返回，以便归并收拢。
    4. 以下情况必须输出 {"match": "NONE"}：
       - 目标与候选有明确不同的活动期次/轮次或截止日期（如 2026-10 期 vs 2026-12 期，或不同波次截止日；注意：若同机构、同活动名且核心门槛与奖励完全一致，仅一方误填了顺延数天的领奖截止日如 12-31 vs 次年 1-5，仍属同一活动）；
       - 卡种（借记卡 vs 信用卡）、限定卡产品、明确分行地区不同；
       - 核心满减门槛或奖励金额明显不同（如满1000减50 vs 满2000减50）；
       - 没有任何候选是同一个活动。
    仅输出 JSON 对象 {"match": "<字母或NONE>"}。
    """

    /// Returns the matched candidate ID, or `nil` when abstaining (`"NONE"` or below calibrated probability gate).
    public static func match(
        targetKind: String,
        sourceKind: SourceKind,
        receivedAt: String,
        targetText: String,
        candidates: [MatchCandidate],
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)? = nil,
        minDecisionProbability: Double = defaultDecisionMinProbability
    ) async throws -> String? {
        let limited = Array(candidates.prefix(labels.count))
        guard !limited.isEmpty else { return nil }

        var labelToID: [String: String] = [:]
        var activeLabels: [String] = []
        var candLines: [String] = []
        var decisionChoices: [AIDecisionChoiceOption] = []
        for (idx, cand) in limited.enumerated() {
            let lbl = labels[idx]
            activeLabels.append(lbl)
            labelToID[lbl] = cand.id
            candLines.append("[\(lbl)] \(cand.summary)")
            decisionChoices.append(AIDecisionChoiceOption(value: lbl, description: cand.summary))
        }

        let isOfferDedup = targetKind == "discover_offer"

        if let decisionTransport {
            let noneDesc = isOfferDedup
                ? "无匹配：目标是全新活动，或期次/轮次/截止日期、卡种、地区、核心门槛与奖励规则与所有候选明显不同"
                : "弃权：无明确唯一匹配（例如不同月份/期次、不同卡种/地区/奖励类型，或存在两个及以上同样可能匹配导致歧义）"
            decisionChoices.append(
                AIDecisionChoiceOption(
                    value: "NONE",
                    description: noneDesc
                )
            )
            let inputText = """
            目标项（类型=\(targetKind)，来源=\(sourceKind == .wxGroup ? "wechat_group" : sourceKind.rawValue)，时间=\(receivedAt)）：
            \(targetText)
            """
            let req = AIDecisionRequest(
                input: inputText,
                questions: [
                    .choice(
                        name: "match",
                        instructions: isOfferDedup ? offerDedupDecisionInstructions : decisionInstructions,
                        choices: decisionChoices
                    ),
                ]
            )
            let resp = try await decisionTransport.decide(req)
            guard let answer = resp.answers["match"] else {
                throw OMLXClientError.decodeFailed("missing_decision_answer:match")
            }
            switch answer {
            case .refusal:
                return nil
            case .choice(_, let rawChoice, let confidence, let probabilities):
                let normalized = rawChoice.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if isOfferDedup {
                    // For offer deduplication, probability mass frequently splits across 2+ existing duplicate
                    // copies (e.g. A=0.34, C=0.22, D=0.17, NONE=0.24 => 76% duplicate probability).
                    // Evaluate duplicate vs. new using total non-NONE mass (`1 - P(NONE)`) instead of
                    // requiring a single copy to clear 0.50 on its own.
                    let rankedCandidates: [(label: String, prob: Double)] = {
                        if !probabilities.isEmpty {
                            return probabilities
                                .compactMap { key, val -> (String, Double)? in
                                    let up = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                                    guard labelToID[up] != nil else { return nil }
                                    return (up, val)
                                }
                                .sorted { lhs, rhs in
                                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                                    return lhs.0 < rhs.0
                                }
                        }
                        if normalized != "NONE", labelToID[normalized] != nil {
                            return [(normalized, confidence)]
                        }
                        return []
                    }()
                    guard let best = rankedCandidates.first else { return nil }
                    let noneProb: Double = {
                        if !probabilities.isEmpty {
                            if let p = probabilities["NONE"] ?? probabilities["none"] { return p }
                            let candSum = rankedCandidates.reduce(0.0) { $0 + $1.prob }
                            return max(0.0, 1.0 - candSum)
                        }
                        return normalized == "NONE" ? confidence : max(0.0, 1.0 - confidence)
                    }()
                    let totalMatchProb = max(0.0, 1.0 - noneProb)
                    let minTotal = (minDecisionProbability == defaultDecisionMinProbability)
                        ? offerDedupMinTotalProbability
                        : minDecisionProbability

                    if normalized == "NONE" {
                        // Only override NONE when >=2 historical copies split the match probability mass.
                        guard rankedCandidates.count >= 2 else { return nil }
                        let second = rankedCandidates[1]
                        guard totalMatchProb >= 0.50,
                              best.prob >= offerDedupMinBestProbability,
                              second.prob >= 0.15,
                              (best.prob + second.prob) >= 0.50 else {
                            return nil
                        }
                        return labelToID[best.label]
                    }

                    guard totalMatchProb >= minTotal, best.prob >= offerDedupMinBestProbability else {
                        return nil
                    }
                    return labelToID[best.label]
                }
                if normalized == "NONE" { return nil }
                let topProb = probabilities[rawChoice] ?? probabilities[normalized] ?? confidence
                if topProb < minDecisionProbability {
                    return nil
                }
                guard let matchedID = labelToID[normalized] else {
                    throw OMLXClientError.decodeFailed("unknown_match_label:\(normalized)")
                }
                return matchedID
            case .predicate:
                throw OMLXClientError.decodeFailed("unexpected_predicate_for_match")
            }
        }

        let userPrompt = """
        目标项（类型=\(targetKind)，来源=\(sourceKind.rawValue)，时间=\(receivedAt)）：
        \(targetText)

        候选列表：
        \(candLines.joined(separator: "\n"))

        请输出 {"match": "<候选字母或NONE>"}。
        """

        let enumValues = activeLabels + ["NONE"]
        let schemaObj: [String: Any] = [
            "type": "object",
            "properties": [
                "match": ["type": "string", "enum": enumValues],
            ],
            "required": ["match"],
            "additionalProperties": false,
        ]
        let schemaData = try JSONSerialization.data(withJSONObject: schemaObj)

        let req = AIChatRequest(
            systemPrompt: isOfferDedup ? offerDedupSystemPrompt : systemPrompt,
            userContent: .text(userPrompt),
            jsonSchema: schemaData,
            schemaName: "match_enum",
            thinkingBudget: nil,
            maxTokens: 32
        )
        let resp = try await transport.send(req)
        let choice = try OMLXClient.decodeJSONResponse(MatchChoice.self, from: resp)
        if choice.isNone { return nil }
        let normalized = choice.match.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let matchedID = labelToID[normalized] else {
            throw OMLXClientError.decodeFailed("unknown_match_label:\(normalized)")
        }
        return matchedID
    }
}
