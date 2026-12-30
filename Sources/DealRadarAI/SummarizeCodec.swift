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

    private static let maxEvidencePromptChars = 8_000

    public static func summarize(
        offer: OfferRecord,
        transport: any AIInferenceTransport
    ) async throws -> String {
        var evidenceLines: [String] = []
        var seenNotes: Set<String> = []
        var usedChars = 0
        for ev in offer.evidence {
            let trimmed = ev.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenNotes.insert(trimmed).inserted else { continue }
            let tag = ev.kind == .official ? "官方" : (ev.kind == .community ? "社区(\(ev.speaker ?? "群友"))" : "个人")
            let remaining = maxEvidencePromptChars - usedChars
            guard remaining > 40 else { break }
            let note = trimmed.count > remaining ? String(trimmed.prefix(remaining)) + "…" : trimmed
            let line = "- [\(tag) · \(ev.observedAt.prefix(10))] \(note)"
            evidenceLines.append(line)
            usedChars += line.count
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

    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"</?[A-Za-z][A-Za-z0-9]*(?:\s[^<>]*)?/?>"#)
    private static let unsafeSchemeRegex = try! NSRegularExpression(pattern: #"(?i)\b(javascript|file|data):[^\s)\]]+"#)

    /// Strips `<think>...</think>`, raw HTML tags, and unsafe URL schemes (`javascript:`, `file:`, `data:`).
    public static func sanitizeMarkdown(_ raw: String) -> String {
        var s = OMLXClient.stripThinkingBlocks(raw)
        s = htmlTagRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        s = unsafeSchemeRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
