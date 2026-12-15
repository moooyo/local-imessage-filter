import DealRadarCore
import Foundation

/// Stage-2 local AI one-time / personal-link safety gate (`thinking: off`, fail-closed).
/// Runs strictly AFTER Swift's deterministic personal-token/SSRF URL guard before any OpenGraph fetch.
public enum LinkSafetyCodec {
    public static let systemPrompt = """
    你负责在后台抓取网页 OpenGraph 标题/缩略图预览之前，判断一个外部链接是否属于「一次性链接、个人专属链接、或会触发操作的链接」。
    仅输出 JSON 对象 {"isOneTimeOrPersonal": true|false}。

    核心安全原则：宁可误拦（不抓预览），绝不放行任何一次性/个人专属/可触发操作的链接！

    必须填 true（禁止后台抓取）的情况：
    - 一次性链接、限本人使用、限时激活/验证链接（如“一次性专属链接”“打开失效”“30分钟内激活”）
    - 直接触发报名、领券、领奖、兑换、核销、开通/签约、助力/邀请的行动链接（如“点击立即领取”“点此一键报名”“点击兑换”“帮我助力”）
    - 个人专属账单、个人进度、特邀专享个人入口（如“查看您的账单”“您的专属领取入口”）
    - 短信退订/拒收链接（如“点此退订”）

    填 false（允许后台抓取公开卡片预览）的情况：
    - 面向公众可重复访问的纯信息展示页：活动规则/细则页、活动总览/详情介绍页、FAQ、适用门店名单、卡片权益手册、官网新闻/公告页。
    - 注意：链接携带公开活动编号、城市、语言或渠道参数（如 actId、city、lang、utm_source）仍属于公开信息页，不是个人专属链接。

    仅输出 JSON 对象。
    """

    public static let schemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "isOneTimeOrPersonal": {"type": "boolean"}
      },
      "required": ["isOneTimeOrPersonal"],
      "additionalProperties": false
    }
    """.utf8)

    /// Returns `true` when the link is safe to fetch for OpenGraph preview (`isOneTimeOrPersonal == false`).
    /// Fails closed (`false`) on any transport or JSON decode failure.
    public static func isSafeForOpenGraphPreview(
        url: String,
        surroundingText: String,
        sourceKind: SourceKind,
        sender: String,
        transport: any AIInferenceTransport
    ) async -> Bool {
        let userPrompt = """
        sourceKind: \(sourceKind == .wxGroup ? "wechat_group" : sourceKind.rawValue)
        sender: \(sender)
        待评估链接: \(url)
        完整消息正文: \(surroundingText)
        """
        let req = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: .text(userPrompt),
            jsonSchema: schemaJSON,
            schemaName: "link_safety",
            thinkingBudget: nil,
            maxTokens: 32
        )
        do {
            let resp = try await transport.send(req)
            guard resp.finishReason == "stop" else { return false }
            let data = try OMLXClient.extractJSONData(from: resp.content)
            let decision = try JSONDecoder().decode(LinkSafetyDecision.self, from: data)
            return !decision.isOneTimeOrPersonal
        } catch {
            return false
        }
    }
}
