import DealRadarCore
import Foundation

/// High-throughput batch pre-gate codec for the one-time remote backfill path (e.g. LAN 4090).
/// Screens up to 8 text-only `SourceRecord`s in a single `strict json_schema` object-root
/// `/v1/chat/completions` call, returning per-source `JointGateDecision` values with strict
/// fail-open semantics (any missing ID or transport/decode error falls back to per-source processing).
public enum BatchGateCodec {
    public static let defaultBatchSize = 8
    public static let maxBatchCharacters = 5_000
    public static let maxSnippetCharacters = 600

    public static let systemPrompt = """
    你是高召回批量前置初筛闸门。请对输入中编号 0..N-1 的每一条消息分别判断：
    - hasOffer: 是否包含至少一个明确的、与银行/信用卡/借记卡/卡组织/支付平台/航司/酒店常旅客相关的正向收益新优惠机会（如确定满减、立减金>=5元、0.01/1分购>=5元立减金、保底>=5元的抽奖、报名返现、定时抢券、多倍积分/里程加赠、积分抵现、银行存款/资产提升达标送立减金、办卡首刷礼）。普通刷卡动账/转账扣款/信用卡账单/应还款/自动还款/临额调整/普通退款/月度里程账单/付费分期手续费折扣/无额外立减的纯免息分期/信用卡取现或透支手续费/纯理财年化收益率广告/POS机或码牌推广/验证码/快递、纯个人回执、仅讨论已得刷卡金/卡券余额或使用门槛的内容、无保底纯概率抽奖/盲盒/开运签/几毛至3元蝇头小券、微信「摇优惠/摇一摇」、运营商普通话费流量套餐、基金体验券/付费保险搭售、免费听歌卡、拼多多砍一刀助力、群友二手出收代拍卡商、纯电商/商场/餐厅门店商品广告、已售罄失效信息、群聊闲聊提问填 false；混合消息后半段附带真实新活动填 true。
    - hasFact: 仅对本人短信/官方个人通知判断是否包含与银行/信用卡/支付平台/卡组织/航司/酒店常旅客相关的「个人活动报名/达标/进度/发券/刷卡金转入返还或撤销冲回/核销/余额事实」（宁可误放复核，绝不漏判；特别是「刷卡金转入」「刷卡金撤销」「返现扣回」「您已达标」「消费可获得返现」「报名成功」「立减金券码」必须填 true！普通消费动账/转账扣款/账单应还款/还款成功/临额调整/普通商户退款/分期或借款贷款营销/白金卡升级提额资格邀请/电商礼品卡绑定通知/月度里程账单/验证码/快递/纯公开广告、普通餐饮零售门店如海底捞自身的会员赠菜/优惠券提醒、以及移动/联通/电信运营商自身的宽带营销/话费积分/附赠视频会员通知填 false）。凡是标记为 (wx_group · ...) 的微信群聊一律填 false（群聊不产出个人回执）。
    严格按编号输出全部消息的 JSON 对象 {"results": [{"id": 0, "hasOffer": false, "hasFact": false}, ...]}，绝不遗漏任何编号。
    """

    public static let schemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "results": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "id":       {"type": "integer"},
              "hasOffer": {"type": "boolean"},
              "hasFact":  {"type": "boolean"}
            },
            "required": ["id", "hasOffer", "hasFact"],
            "additionalProperties": false
          }
        }
      },
      "required": ["results"],
      "additionalProperties": false
    }
    """.utf8)

    private struct BatchGateItem: Decodable {
        let id: Int
        let hasOffer: Bool
        let hasFact: Bool
    }

    private struct BatchGateEnvelope: Decodable {
        let results: [BatchGateItem]
    }

    /// Splits text-only sources into bounded chunks (at most `maxCount` items and `maxChars` characters).
    public static func makeChunks(
        from sources: [SourceRecord],
        maxCount: Int = defaultBatchSize,
        maxChars: Int = maxBatchCharacters
    ) -> [[SourceRecord]] {
        guard !sources.isEmpty else { return [] }
        let safeMaxCount = max(1, maxCount)
        let safeMaxChars = max(500, maxChars)
        var chunks: [[SourceRecord]] = []
        var current: [SourceRecord] = []
        var currentChars = 0

        for src in sources {
            let cost = min(src.rawText.count, maxSnippetCharacters) + 80
            if !current.isEmpty && (current.count >= safeMaxCount || currentChars + cost > safeMaxChars) {
                chunks.append(current)
                current = []
                currentChars = 0
            }
            current.append(src)
            currentChars += cost
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Evaluates a chunk of text-only sources in a single chat completion call.
    /// Returns a map from `source.id` -> `JointGateDecision`. Missing IDs or errors are omitted (fail-open).
    public static func evaluateBatch(
        sources: [SourceRecord],
        transport: any AIInferenceTransport
    ) async -> [String: JointGateDecision] {
        guard !sources.isEmpty else { return [:] }

        var lines: [String] = []
        lines.reserveCapacity(sources.count)
        for (idx, src) in sources.enumerated() {
            let kindLabel = src.kind == .wxGroup ? "wx_group" : src.kind.rawValue
            let raw = src.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let condensed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            let snippet = condensed.count > maxSnippetCharacters
                ? String(condensed.prefix(maxSnippetCharacters)) + "…"
                : condensed
            let sender = (src.senderId ?? src.streamKey).prefix(28)
            lines.append("[\(idx)] (\(kindLabel) · \(sender)): \(snippet)")
        }

        let req = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: .text(lines.joined(separator: "\n")),
            jsonSchema: schemaJSON,
            schemaName: "batch_joint_gate",
            thinkingBudget: nil,
            maxTokens: max(512, sources.count * 40)
        )

        do {
            let resp = try await transport.send(req)
            let envelope = try OMLXClient.decodeJSONResponse(BatchGateEnvelope.self, from: resp)
            var decisions: [String: JointGateDecision] = [:]
            decisions.reserveCapacity(sources.count)
            for item in envelope.results {
                guard item.id >= 0, item.id < sources.count else { continue }
                let src = sources[item.id]
                decisions[src.id] = JointGateDecision(
                    hasOffer: item.hasOffer,
                    offerProbability: item.hasOffer ? 1.0 : 0.0,
                    hasFact: item.hasFact,
                    factProbability: item.hasFact ? 1.0 : 0.0
                )
            }
            return decisions
        } catch {
            // Fail open: omit decisions so the caller falls back to normal per-source processing.
            return [:]
        }
    }
}
