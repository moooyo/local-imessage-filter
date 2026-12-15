import DealRadarCore
import Foundation

/// Explicit Mac-only on-demand read-only Markdown summary over an offer's accumulated raw evidence.
/// Never modifies `user_notes`, Pass 1 fields, schedules, or balances; strips raw HTML and unsafe URL schemes.
public enum SummarizeCodec {
    public static let systemPrompt = """
    你负责根据同一优惠活动积累的多条原始证据（官方细则与群友经验），生成一份简明、客观的中文 Markdown 要点总结供用户快速阅读。
    严格遵守：
    1. 严格区分「官方条款」与「社区经验/避坑」，禁止把群友反馈写成官方承诺。
    2. 禁止编造原文未出现的日期、金额、上限或名额。
    3. 仅使用纯 Markdown 列表与加粗，禁止输出任何 HTML 标签或脚本链接。
    """

    public static func summarize(
        offer: OfferRecord,
        transport: any AIInferenceTransport
    ) async throws -> String {
        let evidenceLines = offer.evidence.map { ev -> String in
            let tag = ev.kind == .official ? "官方" : (ev.kind == .community ? "社区(\(ev.speaker ?? "群友"))" : "个人")
            return "- [\(tag) · \(ev.observedAt.prefix(10))] \(ev.note)"
        }
        let userPrompt = """
        活动：\(offer.issuer) · \(offer.title)
        收益：\(offer.benefit)
        截止：\(offer.deadline ?? "未注明")
        周期：\(offer.cadence ?? "未注明")

        原始证据时间线：
        \(evidenceLines.isEmpty ? "（暂无额外证据）" : evidenceLines.joined(separator: "\n"))
        """
        let req = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: .text(userPrompt),
            jsonSchema: nil,
            schemaName: "offer_summary",
            thinkingBudget: nil,
            maxTokens: 768,
            temperature: 0.1
        )
        let resp = try await transport.send(req)
        return sanitizeMarkdown(resp.content)
    }

    /// Strips `<think>...</think>`, raw HTML tags, and unsafe URL schemes (`javascript:`, `file:`, `data:`).
    public static func sanitizeMarkdown(_ raw: String) -> String {
        var s = raw
        if let think = try? NSRegularExpression(pattern: #"<think>.*?</think>"#, options: [.dotMatchesLineSeparators]) {
            s = think.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        }
        if let html = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: []) {
            s = html.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        }
        if let unsafeScheme = try? NSRegularExpression(pattern: #"(?i)\b(javascript|file|data):[^\s)\]]+"#, options: []) {
            s = unsafeScheme.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
