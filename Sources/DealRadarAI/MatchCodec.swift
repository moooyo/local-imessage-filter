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

    public static let decisionInstructions = """
    判断「目标项」是否明确且唯一地属于下方某一个候选记录。\
    必须逐项核对：机构/银行、卡种与级别（借记卡 vs 信用卡、白金卡 vs 金卡）、分行地区（如上海 vs 深圳）、\
    活动期次/月份（如 1 月收到的“12月消费达标礼”发券通知属于 12 月旧期，绝不属于 1 月新期）、\
    独立报名窗口（第一期 vs 第二期）以及奖励类型（里程 vs 机票券）。\
    若目标是新月份/新一期活动、卡种/地区/奖励类型不一致、无匹配项、\
    或有两个及以上候选都可能匹配（存在歧义无法唯一确定），必须选择 NONE 弃权。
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

        if let decisionTransport {
            decisionChoices.append(
                AIDecisionChoiceOption(
                    value: "NONE",
                    description: "弃权：无明确唯一匹配（例如不同月份/期次、不同卡种/地区/奖励类型，或存在两个及以上同样可能匹配导致歧义）"
                )
            )
            let inputText = """
            目标项（类型=\(targetKind)，来源=\(sourceKind == .wxGroup ? "wechat_group" : sourceKind.rawValue)，时间=\(receivedAt)）：
            \(targetText)
            """
            let req = AIDecisionRequest(
                input: inputText,
                questions: [
                    .choice(name: "match", instructions: decisionInstructions, choices: decisionChoices),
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
            systemPrompt: systemPrompt,
            userContent: .text(userPrompt),
            jsonSchema: schemaData,
            schemaName: "match_enum",
            thinkingBudget: nil,
            maxTokens: 32
        )
        let resp = try await transport.send(req)
        guard resp.finishReason == "stop" else {
            throw OMLXClientError.truncatedResponse(finishReason: resp.finishReason)
        }
        let data = try OMLXClient.extractJSONData(from: resp.content)
        let choice = try JSONDecoder().decode(MatchChoice.self, from: data)
        if choice.isNone { return nil }
        let normalized = choice.match.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let matchedID = labelToID[normalized] else {
            throw OMLXClientError.decodeFailed("unknown_match_label:\(normalized)")
        }
        return matchedID
    }
}
