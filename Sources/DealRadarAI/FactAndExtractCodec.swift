import DealRadarCore
import Foundation

/// Unified Fact & Purpose-Specific Extraction Codecs:
/// - Recall-first `FactGate` (`thinking: off`, `{"hasFact": bool}`)
/// - 18-field `FactRead` (`thinking_budget: 512` + `off` fallback, splitting `issuer` & nullable `campaignName`)
/// - `Extract(Fit)` flat-DNF `FitPredicate` (`thinking: off`, `strict json_schema`)
/// - `Extract(Planning)` opt-in `OfferPlanningRules` suggestion (`thinking_budget: 512` + `off` fallback)
public enum FactAndExtractCodec {
    // MARK: - 1. Recall-First FactGate (19/19 P0 verified)

    public static let factGatePrompt = """
    你负责作为高召回前置闸门，判断一条消息是否包含「个人活动/权益事实」或「微信群活动经验反馈」，仅输出 JSON {"hasFact": true|false}。

    核心原则：宁可误放给下游精细模型复核，绝不漏判任何针对本人的报名、达标、进度、发奖或核销状态。

    必须填 true 的情况：
    - 本人活动报名状态或结果（如“您已报名”“报名成功”“未成功报名”“报名失败”）——即使消息开头写“温馨提示/提醒”或后半段附带活动规则与宣传，也必须填 true
    - 本人活动达标状态（如“您已达标”“当前尚未达标”“未达标”“资格已取消”）——即使附带消费达标引导，也必须填 true
    - 本人活动消费/笔数进度或距达标剩余缺口（如“已累计消费”“还差/距达标差”）
    - 活动奖励预计发放/次月入账/待发奖通知（如“预计下周发放”“次月15日前自动发放”）
    - 奖励领取资格已开放、待手动领取、或领取失败
    - 代金券/立减金/刷卡金/返现已实际发放、到账、自动入账、打入余额，或已入账刷卡金/返现被撤销冲回扣回（如“刷卡金撤销10.00元”）
    - 航司里程或银行积分明确到期提醒（含具体即将到期数量与到期日期，如“有302里程将在2027-01-01到期”）
    - 权益/贵宾厅/卡券已实际核销使用，或明确的权益剩余次数/余额快照
    - 微信群中他人转发的银行回执、到账晒单、或关于活动规则/避坑的经验反馈

    填 false 的情况（仅当全文明确不含上述任何一条）：
    - 普通银行刷卡消费/转账扣款/入账/退款提醒、信用卡账单/应还款/自动还款提醒、临额调整/临时额度通知、月度里程账单通知
    - 短信验证码、快递取件码、12306出票/航班通知
    - 纯公开优惠活动宣传广告（全文没有任何针对“您”的已报名/已达标/尚未达标/发奖/核销状态）
    - 贵宾厅/服务的单纯预约确认或服务后评价邀请（未实际扣减/核销）
    - 信用卡升级/提额/办卡/分期营销邀请（如“您拥有白金卡升级资格/可提额”——属于营销推广而非已获得的待领奖励）
    - 普通餐饮/门店自身发送的会员菜品券或生日/到期提醒（如海底捞免费招牌菜、餐厅会员赠菜/门店优惠券，无银行/支付平台/卡组织/航司/酒店常旅客背景）
    - 通信运营商（中国移动/中国联通/中国电信）自身发送的宽带新装营销、话费积分到账、流量包或套餐附赠视频会员（如优酷/腾讯视频会员）通知（无银行/支付平台/卡组织参与）
    - 微信群普通闲聊、单纯提问（无实际晒单或规则经验）

    仅输出 JSON 对象。
    """

    public static let factGateSchemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "hasFact": {"type": "boolean"}
      },
      "required": ["hasFact"],
      "additionalProperties": false
    }
    """.utf8)

    private struct FactGateResponse: Decodable {
        let hasFact: Bool
    }

    public static func runFactGate(
        source: SourceRecord,
        transport: any AIInferenceTransport
    ) async throws -> Bool {
        let req = AIChatRequest(
            systemPrompt: factGatePrompt,
            userContent: .text(OMLXClient.formatSourceInput(source)),
            jsonSchema: factGateSchemaJSON,
            schemaName: "fact_gate",
            thinkingBudget: nil,
            maxTokens: 32
        )
        let resp = try await transport.send(req)
        return try OMLXClient.decodeJSONResponse(FactGateResponse.self, from: resp).hasFact
    }

    // MARK: - 2. FactRead (b512 + off fallback)

    public static let factReadPrompt = """
    你负责从授权素材中提取「个人参与/权益事实」或「微信群社区反馈」。
    仅输出 JSON 对象 {"facts": [...]}（无相关事实时返回 {"facts": []}）。facts 中每条对象必须包含以下 18 个字段（原文未明确提及则填 null，绝不编造）：
    - "src": 输入中的块编号（如 "B1"）
    - "evidenceQuote": 从该块逐字原样复制只证明本次动作的最短完整分句，保留对应日期和金额；同一块有多笔时分别摘录，不要改写，不要拼入广告，绝对禁止在中文与数字/英文之间添加空格（如原文“12月”“200元”严禁写成“12 月”“200 元”）；无法逐字定位填 null
    - "category": 仅限 ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"] 之一
    - "polarity": 仅限 ["confirmed", "negated_or_failed", "expected_future", "attributed_other"] 之一
    - "issuer": 机构/银行/品牌名称（必填）
    - "campaignName": 原文明确点名的具体活动名称或 null（泛泛消费提醒或只提银行未提具体活动名时必须填 null！）
    - "summary": 简明中文描述原文事实（禁止自行计算或编造数字）
    - "quantity": 整数或 null（如“2张25元券”填 2；两张独立券码拆为两条各填 1）
    - "amount": 精确数字或 null（无明确数值或仅通知达标时填 null）
    - "unit": 仅限 ["cny", "usd", "hkd", "count", "points", "miles", "percent"] 或 null
    - "progressKind": 仅当 category 为 "progress" 或 "achievement" 时从 ["total", "delta", "remaining_gap", "achieved"] 中选填，否则填 null（“还差/距达标差”必须填 "remaining_gap"）
    - "cutoffDate": ISO 日期 "YYYY-MM-DD" 或 null（仅限原文明确写出的过去数据截至日或已发生核销日；未来日期绝不能填 cutoffDate，未写明填 null）
    - "credentialCode": 原文明确给出的独立券码/兑换码或 null（严禁填入验证码或预约号）
    - "expiresAt": ISO 日期 "YYYY-MM-DD" 或 null（仅限券/权益有效期或领取截止日；官方最迟发放日必须放 payoutDeadline）
    - "period": 归属周期（如 "2026-12"、"2027-01"）或 null
    - "cardLast4": 原文明确提及的 4 位卡尾号或 null
    - "rewardKind": 仅当 category 为 "award_promised"、"claim_unlocked" 或 "award_delivered" 时从 ["voucher", "cash_credit"] 中选填（可核销券/立减金/代金券/独立券码填 "voucher"；直接入账信用卡/银行账户的现金返还/返现/账单抵扣填 "cash_credit"），无法确定或其他类别填 null
    - "payoutDeadline": ISO 日期 "YYYY-MM-DD" 或 null（仅当原文明确给出官方最迟/最晚发放或入账截止日如“最迟12月22日发放”“次月15日前入账”时填写；“预计/大约/前后”等估计时间绝不能填 payoutDeadline）

    安全红线与精确边界：
    1. 否定与失败：出现“未成功报名/报名失败”用 category="enrollment"，“尚未达标/资格已取消”用 category="achievement"，“领取失败”用 category="claim_unlocked"，polarity 必须为 "negated_or_failed"，绝不能标为 "confirmed"。同一消息包含多个状态（如“上月已达标，本月尚未达标且暂未报名”）必须拆条分别输出，不可漏掉“本月尚未达标”的 achievement(negated_or_failed)。
    2. 达标、未来承诺、待领与已发放：
       - “您已达标……奖励将于次月10日前发放”必须输出一条 achievement(confirmed)（不可只写 award_promised 而丢掉达标事实）。
       - “您已报名……达标后次月15日前发放”必须输出一条 enrollment(confirmed)。
       - 尚未到账的预计/待发放通知用 category="award_promised" 且 polarity="expected_future"（仅官方明确最迟发放日填 payoutDeadline，预计时间填 null），绝不能标为 award_delivered。
       - “已获领取资格请手动领取”用 category="claim_unlocked" 且 polarity="confirmed"（领取截止日填 expiresAt）。
       - 实际已发放券码或刷卡金/返现已自动入账，统一用 category="award_delivered" 且 polarity="confirmed"（现金入账填 rewardKind="cash_credit"，券/立减金填 rewardKind="voucher"；两张不同券码拆为两条各填 quantity=1 与 credentialCode）。
       - 已入账的刷卡金/返现因退款等原因被撤销冲回（如“刷卡金撤销10.00元”“返现扣回”），填 category="award_delivered", polarity="negated_or_failed", rewardKind="cash_credit", amount 填正数金额（如 10.0），unit="cny"（负向冲回符号由程序自动处理）。
       - 航司里程或银行积分明确到期提醒（仅限原文同时写明具体即将到期数量和明确到期日，如“有302里程将在2027-01-01到期”或“龙积分12500分将于12月31日到期”），填 category="award_delivered", polarity="confirmed", quantity=1, unit="miles"（里程）或 "points"（积分）, amount 填即将到期数量, expiresAt 填到期 ISO 日期, rewardKind="voucher"；普通月度里程账单或未写明到期数量/日期的积分余额通知返回 []。
    3. 微信群硬边界：当 sourceKind="wechat_group" 时，绝不能输出任何个人 confirmed 事实！群友转发银行报名短信、晒单到账、分享避坑/不计入规则经验，必须输出 category="community_report" 且 polarity="attributed_other"（切勿漏判返回 []）；普通群聊问句、闲聊、或纯公开活动分享返回 []。
    4. 噪声与纯公开活动宣传硬排除：普通刷卡消费/入账/退款/可用额度提醒、信用卡账单、验证码、快递、12306出票、贵宾厅预约确认/邀请评价、信用卡升级/提额/分期营销邀请（如“白金卡升级资格/可提额度”绝不能标为 claim_unlocked）、普通餐饮/零售门店自身发送的会员赠菜/到期券提醒（如海底捞免费菜等）、通信运营商（移动/联通/电信）自身发送的宽带营销/话费积分/流量包或套餐附赠视频会员通知（无银行/支付/卡组织/航司/酒店常旅客背景）、以及纯公开优惠活动宣传/预告广告（无针对“您”的报名/达标/进度/发奖/核销状态），一律返回 []！混合消息前半段是个人回执、后半段另附公开新活动宣传时，只提取前半段个人事实，绝对禁止把后半段公开活动写成 award_promised/usage/enrollment！
    5. 进度缺口与权益核销：“目标8000元，距达标还差2400元”是当前确认进度，必须填 category="progress", polarity="confirmed", progressKind="remaining_gap", amount=2400, unit="cny"，禁止标为 expected_future，禁止自行减法编造 5600；明确“已核销1次，剩余5次”输出两条："usage"(confirmed) 与 "balance_checkpoint"(confirmed)。
    仅输出 JSON 对象 {"facts": [...]}。
    """

    public static let factReadSchemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "facts": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "src":            {"type": "string"},
              "category":       {"type": "string", "enum": ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"]},
              "polarity":       {"type": "string", "enum": ["confirmed", "negated_or_failed", "expected_future", "attributed_other"]},
              "issuer":         {"type": "string"},
              "campaignName":   {"type": ["string", "null"]},
              "summary":        {"type": "string"},
              "quantity":       {"type": ["integer", "null"]},
              "amount":         {"type": ["number", "null"]},
              "unit":           {"type": ["string", "null"], "enum": ["cny", "usd", "hkd", "count", "points", "miles", "percent", null]},
              "progressKind":   {"type": ["string", "null"], "enum": ["total", "delta", "remaining_gap", "achieved", null]},
              "cutoffDate":     {"type": ["string", "null"]},
              "credentialCode": {"type": ["string", "null"]},
              "expiresAt":      {"type": ["string", "null"]},
              "period":         {"type": ["string", "null"]},
              "cardLast4":      {"type": ["string", "null"]},
              "rewardKind":     {"type": ["string", "null"], "enum": ["voucher", "cash_credit", null]},
              "payoutDeadline": {"type": ["string", "null"]},
              "evidenceQuote":  {"type": ["string", "null"]}
            },
            "required": ["src", "category", "polarity", "issuer", "campaignName", "summary", "quantity", "amount", "unit", "progressKind", "cutoffDate", "credentialCode", "expiresAt", "period", "cardLast4", "rewardKind", "payoutDeadline", "evidenceQuote"],
            "additionalProperties": false
          }
        }
      },
      "required": ["facts"],
      "additionalProperties": false
    }
    """.utf8)

    private struct FactReadEnvelope: Decodable {
        let facts: [FactReadItem]

        enum CodingKeys: String, CodingKey { case facts }

        init(from decoder: Decoder) throws {
            if let container = try? decoder.container(keyedBy: CodingKeys.self),
               let wrapped = try? container.decode([FactReadItem].self, forKey: .facts) {
                self.facts = wrapped
                return
            }
            let single = try decoder.singleValueContainer()
            self.facts = try single.decode([FactReadItem].self)
        }
    }

    public static func runFactRead(
        source: SourceRecord,
        transport: any AIInferenceTransport
    ) async throws -> [FactReadItem] {
        let envelope: FactReadEnvelope = try await OMLXClient.decodeWithThinkingFallback(
            transport: transport,
            systemPrompt: factReadPrompt,
            userContent: .text(OMLXClient.formatSourceInput(source)),
            schema: factReadSchemaJSON,
            schemaName: "fact_read",
            thinkingBudget: 512,
            maxThinkingOutputTokens: 768
        )
        let raw = envelope.facts
        let blocksById = Dictionary(uniqueKeysWithValues: source.evidenceBlocks.map { ($0.id, $0.text) })
        return raw.map { item in
            let anchor = item.src.trimmingCharacters(in: .whitespacesAndNewlines)
            let blockText = blocksById[anchor] ?? source.rawText
            let snapped = snapEvidenceQuote(item.evidenceQuote, in: blockText)
            let normCutoff = normalizeFactDate(item.cutoffDate)
            let normExpires = normalizeFactDate(item.expiresAt)
            let normPayout = normalizeFactDate(item.payoutDeadline)
            guard snapped != item.evidenceQuote
                    || normCutoff != item.cutoffDate
                    || normExpires != item.expiresAt
                    || normPayout != item.payoutDeadline else {
                return item
            }
            return FactReadItem(
                src: item.src,
                category: item.category,
                polarity: item.polarity,
                issuer: item.issuer,
                campaignName: item.campaignName,
                summary: item.summary,
                quantity: item.quantity,
                amount: item.amount,
                unit: item.unit,
                progressKind: item.progressKind,
                cutoffDate: normCutoff,
                credentialCode: item.credentialCode,
                expiresAt: normExpires,
                period: item.period,
                cardLast4: item.cardLast4,
                rewardKind: item.rewardKind,
                payoutDeadline: normPayout,
                evidenceQuote: snapped
            )
        }
    }

    private static let nonISOFactDateRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})[日号]?$"#
    )

    /// Normalizes fact date fields (`expiresAt`, `payoutDeadline`, `cutoffDate`) from non-ISO Chinese,
    /// dot, or slash formats (`2027年1月1日`, `2027.01.31`, `2027/01/31`) to `YYYY-MM-DD`, while
    /// preserving valid ISO-8601 timestamps and rejecting impossible calendar dates (`2026-02-29`, `4月31日`).
    public static func normalizeFactDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let civil = CivilDate(isoString: trimmed) {
            return civil.isoString
        }
        if ISO8601Timestamp.date(from: trimmed) != nil {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let m = nonISOFactDateRegex.firstMatch(in: trimmed, range: range),
           let ry = Range(m.range(at: 1), in: trimmed),
           let rm = Range(m.range(at: 2), in: trimmed),
           let rd = Range(m.range(at: 3), in: trimmed),
           let y = Int(trimmed[ry]),
           let mo = Int(trimmed[rm]),
           let d = Int(trimmed[rd]),
           (1900...2200).contains(y),
           (1...12).contains(mo),
           (1...CivilDate.daysInMonth(year: y, month: mo)).contains(d) {
            return CivilDate(year: y, month: mo, day: d).isoString
        }
        return nil
    }

    /// Reconciles CJK/ASCII spacing drift (e.g. Qwen3.5 emitting `"12 月"` or `"200 元"` for `"12月"`/`"200元"`)
    /// back to the exact verbatim slice in `blockText` without relaxing character-level fidelity.
    /// Returns `nil` for whitespace-only quotes, snaps repeated occurrences when every matched verbatim
    /// slice is identical, and preserves the trimmed quote unchanged when zero or conflicting slices match.
    public static func snapEvidenceQuote(_ quote: String?, in blockText: String) -> String? {
        guard let raw = quote?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if blockText.contains(raw) {
            return raw
        }
        let target = Array(raw.filter { !$0.isWhitespace })
        guard !target.isEmpty else { return nil }

        // Single-pass O(N + M) whitespace-skipping matcher (zero dynamic NSRegularExpression compilation).
        // Records non-whitespace character indices in `blockText` and searches for `target`.
        var nonWSChars: [Character] = []
        var nonWSIndices: [String.Index] = []
        nonWSChars.reserveCapacity(blockText.count)
        nonWSIndices.reserveCapacity(blockText.count)
        var idx = blockText.startIndex
        while idx < blockText.endIndex {
            let ch = blockText[idx]
            if !ch.isWhitespace {
                nonWSChars.append(ch)
                nonWSIndices.append(idx)
            }
            idx = blockText.index(after: idx)
        }

        let m = target.count
        guard nonWSChars.count >= m else { return raw }

        var matchedSlice: String?
        let lastStart = nonWSChars.count - m
        var pos = 0
        while pos <= lastStart {
            if nonWSChars[pos] == target[0] {
                var k = 1
                while k < m && nonWSChars[pos + k] == target[k] {
                    k += 1
                }
                if k == m {
                    let startIdx = nonWSIndices[pos]
                    let endIdx = blockText.index(after: nonWSIndices[pos + m - 1])
                    let slice = String(blockText[startIdx..<endIdx])
                    if let existing = matchedSlice {
                        if existing != slice {
                            // Ambiguous (distinct verbatim slices match): preserve original trimmed quote unchanged.
                            return raw
                        }
                    } else {
                        matchedSlice = slice
                    }
                    pos += m
                    continue
                }
            }
            pos += 1
        }

        return matchedSlice ?? raw
    }

    // MARK: - 3. Extract(Fit) Flat DNF (20/20 verified)

    public static let fitSystemPrompt = """
    你负责把中文优惠活动的「参与资格/适用卡种条款」提取为平铺 DNF（析取范式）结构，供程序与用户的持卡列表做三值逻辑匹配（适用 / 待定 / 不适用）。
    严格遵守以下规则：
    1. clauses 数组表示“或（OR）”关系；数组内每个对象表示“同一张卡必须同时满足的且（AND）”条件。
       - 如果活动对所有用户/不限银行开放，clauses 返回 []。
    2. 机构名尽量归一化为标准中文全称（如 招行->招商银行，工行->工商银行，建行->建设银行，农行->农业银行，中行->中国银行，交行->交通银行，浦发->浦发银行，中信->中信银行，广发->广发银行，兴业->兴业银行，平安->平安银行，光大->光大银行，民生->民生银行，北银->北京银行）。
    3. 严禁编造原文未写明的条件：未提及的字段必须填 null。
       - 若限定具体卡种名（如“经典白”“星座卡”“Safari卡”“大山白”），填入 specificProduct。
       - 若写“指定白金卡”但未列出具体卡名，填 minTier:"platinum" 并将 hasUnmodeledCondition 设为 true。
    4. audience 规则：明确写“新户/首次办卡”填 "new_customer"；明确写“老户/存量客户”填 "existing_customer"；明确写“受邀/特邀/收到短信者”填 "invited"；其余填 null。
    5. exclusions 仅记录原文明确排除的卡种/属性（如“不含商务卡”“附属卡不参与”“分期卡除外”）。
    6. hasUnmodeledCondition：仅当存在无法仅凭持卡列表确定的身份/资产/历史门槛时设为 true（如“受邀客户”“近6个月未消费”“日均资产达50万”）。支付渠道（微信支付、云闪付、支付宝）与消费商户不属于持卡资格门槛，绝不因此设为 true。
    仅输出符合 schema 的 JSON 对象。
    """

    public static let fitSchemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "clauses": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "bank":            {"type": ["string", "null"]},
              "cardType":        {"type": ["string", "null"], "enum": ["credit", "debit", null]},
              "network":         {"type": ["string", "null"], "enum": ["unionpay", "visa", "mastercard", "amex", "jcb", null]},
              "minTier":         {"type": ["string", "null"], "enum": ["classic", "gold", "platinum", "infinite", null]},
              "specificProduct": {"type": ["string", "null"]},
              "region":          {"type": ["string", "null"]},
              "audience":        {"type": ["string", "null"], "enum": ["all", "new_customer", "existing_customer", "invited", null]}
            },
            "required": ["bank", "cardType", "network", "minTier", "specificProduct", "region", "audience"],
            "additionalProperties": false
          }
        },
        "exclusions": {"type": "array", "items": {"type": "string"}},
        "hasUnmodeledCondition": {"type": "boolean"}
      },
      "required": ["clauses", "exclusions", "hasUnmodeledCondition"],
      "additionalProperties": false
    }
    """.utf8)

    private struct RawFitResponse: Decodable {
        let clauses: [SingleCardClause]
        let exclusions: [String]
        let hasUnmodeledCondition: Bool
    }

    public static func extractFit(
        termsText: String,
        transport: any AIInferenceTransport
    ) async throws -> FitPredicate {
        let req = AIChatRequest(
            systemPrompt: fitSystemPrompt,
            userContent: .text("活动条款：\(termsText)"),
            jsonSchema: fitSchemaJSON,
            schemaName: "fit_predicate",
            thinkingBudget: nil,
            maxTokens: 512
        )
        let resp = try await transport.send(req)
        let raw = try OMLXClient.decodeJSONResponse(RawFitResponse.self, from: resp)
        return FitPredicate(
            clauses: raw.clauses,
            exclusions: raw.exclusions,
            hasUnmodeledCondition: raw.hasUnmodeledCondition,
            unknownNotes: []
        )
    }

    // MARK: - 4. Extract(Planning) Opt-In on Track (b512 + off fallback)

    public static let planningSystemPrompt = """
    你负责在用户点击“跟踪/设提醒”时，从活动描述和原始证据中提取可编辑的日程建议（报名方式、报名截止日、适用星期、定时开抢时间、支付渠道）。
    原文未写明的字段一律填 null，绝不编造时间。仅输出 JSON 对象。
    """

    public static let planningSchemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "enrollmentMode":     {"type": ["string", "null"], "enum": ["manual", "auto", "none", "unknown", null]},
        "enrollmentDeadline": {"type": ["string", "null"]},
        "paymentChannel":     {"type": ["string", "null"]},
        "validWeekdays":      {"type": ["array", "null"], "items": {"type": "integer"}},
        "dropSchedule": {
          "type": ["object", "null"],
          "properties": {
            "cadence":    {"type": "string", "enum": ["daily", "weekly", "monthly", "one_time"]},
            "hour":       {"type": "integer"},
            "minute":     {"type": "integer"},
            "timezone":   {"type": "string"},
            "weekdays":   {"type": ["array", "null"], "items": {"type": "integer"}},
            "dayOfMonth": {"type": ["integer", "null"]},
            "oneTimeDate": {"type": ["string", "null"]}
          },
          "required": ["cadence", "hour", "minute", "timezone", "weekdays", "dayOfMonth", "oneTimeDate"],
          "additionalProperties": false
        }
      },
      "required": ["enrollmentMode", "enrollmentDeadline", "paymentChannel", "validWeekdays", "dropSchedule"],
      "additionalProperties": false
    }
    """.utf8)

    private struct RawDropSchedule: Decodable {
        let cadence: DropCadence
        let hour: Int
        let minute: Int
        let timezone: String
        let weekdays: [Int]?
        let dayOfMonth: Int?
        let oneTimeDate: String?
    }

    private struct RawPlanningResponse: Decodable {
        let enrollmentMode: EnrollmentMode?
        let enrollmentDeadline: String?
        let paymentChannel: String?
        let validWeekdays: [Int]?
        let dropSchedule: RawDropSchedule?
    }

    private static let maxPlanningEvidenceChars = 8_000

    public static func extractPlanningSuggestion(
        offer: OfferRecord,
        transport: any AIInferenceTransport
    ) async throws -> OfferPlanningRules {
        var lines: [String] = []
        var seen: Set<String> = []
        var used = 0
        for ev in offer.evidence {
            let trimmed = ev.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            let remaining = maxPlanningEvidenceChars - used
            guard remaining > 40 else { break }
            let slice = trimmed.count > remaining ? String(trimmed.prefix(remaining)) + "…" : trimmed
            lines.append(slice)
            used += slice.count
        }
        let evidenceText = lines.joined(separator: "\n")
        let userPrompt = """
        机构：\(offer.issuer)
        标题：\(offer.title)
        收益：\(offer.benefit)
        周期：\(offer.cadence ?? "未注明")
        截止：\(offer.deadline ?? "未注明")
        路径：\(offer.path ?? "未注明")
        原始证据：
        \(evidenceText)
        """
        let raw: RawPlanningResponse = try await OMLXClient.decodeWithThinkingFallback(
            transport: transport,
            systemPrompt: planningSystemPrompt,
            userContent: .text(userPrompt),
            schema: planningSchemaJSON,
            schemaName: "offer_planning_rules",
            thinkingBudget: 512,
            maxThinkingOutputTokens: 512
        )
        let drop: DropSchedule? = raw.dropSchedule.map { d in
            DropSchedule(
                cadence: d.cadence,
                hour: max(0, min(23, d.hour)),
                minute: max(0, min(59, d.minute)),
                timezone: d.timezone.isEmpty ? "Asia/Shanghai" : d.timezone,
                weekdays: d.weekdays,
                dayOfMonth: d.dayOfMonth,
                oneTimeDate: d.oneTimeDate.flatMap { CivilDate(isoString: $0) }
            )
        }
        return OfferPlanningRules(
            enrollmentMode: raw.enrollmentMode,
            enrollmentDeadline: raw.enrollmentDeadline,
            paymentChannel: raw.paymentChannel,
            validWeekdays: raw.validWeekdays,
            periodQuota: nil,
            dropSchedule: drop,
            tiers: nil
        )
    }
}
