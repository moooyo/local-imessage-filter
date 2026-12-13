import Foundation

/// JSON Schema factories compatible with Anthropic `output_config.format`, OpenAI `json_schema` (`strict: true`),
/// and (via `toGeminiSchema`) Gemini `responseSchema`.
public enum CloudJSONSchemaSpec {
    /// Static field-semantics contract appended to Cloud/LAN system prompts so grammar-only OpenAI-compatible
    /// servers (such as oMLX, vLLM, llama.cpp, or LM Studio) that ignore `json_schema` `description` fields
    /// still follow the exact same field definitions as Apple FoundationModels `@Guide` annotations.
    static let extractionFieldGuidance: String = """
    【JSON 字段填写规范】
    - messageType：严格六选一（actionable_deal / card_or_limit_ad / enrollment_receipt / auto_credited_notice / insurance_or_wealth / other_noise）；isDeal 仅在 actionable_deal 时为 true，非目标优惠时其余字符串字段填空字符串、数组填空数组、targetValue 填 0。特别注意：活动达标/中奖后发来兑换码、券码，或提醒用户在截止日前登录 App 领取/兑换的奖励，必须填 actionable_deal（绝不是 auto_credited_notice）。
    - offerKind：campaign（需报名/受邀、累计消费满X元或满X笔、多档阶梯、乘机满X次、每日/每周/每月周期循环、资产提升/排名赛等需追踪进度的任务）或 reward（已达标可领奖、已有兑换码/口令、直接点击领券、里程/券到期提醒，以及无报名/无累计/无周期的单笔消费/充值/还款即时满减、随机立减、即减或单笔直接返现）；非目标优惠留空。
    - recurrence / recurrenceNote：仅 campaign 填写（one_time 一次性或单个具体月份 / daily / weekly / monthly，recurrenceNote 填周期补充如「每周五」「每月限1次」，one_time 或非 campaign 留空）。
    - progressUnit / targetValue：仅 campaign 填写（cny 满X元人民币 / usd 满X美元 / count 满X笔、次或航段 / points 累计X里程或积分 / checklist 无具体数值门槛且 targetValue=0）；严禁把奖励金额填入 targetValue。若任务以消费笔数或次数计数（如「满6笔（每笔满20元）」「每日满1笔（单笔满10元）」），progressUnit 必须填 count、targetValue 填笔数（如 6、1），单笔限制放入 conditions。
    - tiersSummary：存在多档位时填「数值:奖励」中文数组（如 ["5000:20元刷卡金", "20000:88元刷卡金"]），无则空数组。
    - rewardDescription / payoutTiming：仅 campaign 填写；rewardDescription 填达标后的奖励内容，payoutTiming 用简体中文原文描述发放时间或规则（如「次月15日前入账」），严禁输出英文代号，未注明则留空。
    - isCompletionNotice / completedCampaignHint：若消息宣布某项活动已达标/奖励已解锁并提醒领取/兑换，isCompletionNotice 填 true，completedCampaignHint 填原活动简称（如「月月刷」「暑期飞行挑战赛」）；否则填 false 与空字符串。
    - startTime / expireTime / rawTimeText：仅原文明确出现时填 YYYY-MM-DD 或 YYYY-MM-DD HH:mm 与原文时间片段，无则全空，严禁填入基准时间。
    - codesAndPassphrases / links / participationGuide：codesAndPassphrases 仅填原文纯优惠码、兑换码或口令（不填 URL 和银行英文 Logo）；links 仅填原文或图片中的精确 URL（严禁编造）；participationGuide 用一句简明简体中文说明领取或参与入口。
    """

    /// Strict schema for Cloud & local/LAN OpenAI-compatible servers.
    /// Keeps all 25 fields strictly required (preventing lazy field omission on positive deals) while deduplicating
    /// verbose Chinese descriptions already covered by `extractionFieldGuidance` (~65% smaller schema payload).
    static func extraction() -> [String: Any] {
        return [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "messageType": [
                    "type": "string",
                    "description": "消息意图六选一",
                    "enum": [
                        "actionable_deal",
                        "card_or_limit_ad",
                        "enrollment_receipt",
                        "auto_credited_notice",
                        "insurance_or_wealth",
                        "other_noise"
                    ]
                ],
                "isDeal": ["type": "boolean", "description": "仅 actionable_deal 为 true"],
                "offerKind": ["type": "string", "description": "campaign 或 reward", "enum": ["campaign", "reward", ""]],
                "recurrence": ["type": "string", "description": "活动周期", "enum": ["one_time", "daily", "weekly", "monthly", ""]],
                "recurrenceNote": ["type": "string", "description": "周期补充说明"],
                "progressUnit": ["type": "string", "description": "活动门槛单位", "enum": ["cny", "usd", "count", "points", "checklist", ""]],
                "targetValue": ["type": "number", "description": "任务门槛数值（非奖励额）"],
                "tiersSummary": ["type": "array", "description": "多档位「数值:奖励」列表", "items": ["type": "string"]],
                "rewardDescription": ["type": "string", "description": "campaign 达标奖励内容"],
                "payoutTiming": ["type": "string", "description": "奖励发放时间简体中文描述"],
                "isCompletionNotice": ["type": "boolean", "description": "是否达标领奖通知"],
                "completedCampaignHint": ["type": "string", "description": "达标原活动简称"],
                "confidence": ["type": "number", "description": "置信度 0.0-1.0"],
                "reason": ["type": "string", "description": "一句话判定依据"],
                "domain": ["type": "string", "description": "真实出资机构大类", "enum": ["银行", "卡组织", "支付平台", "航司", ""]],
                "issuerName": ["type": "string", "description": "真实出资标准中文机构名"],
                "title": ["type": "string", "description": "精炼简体中文标题"],
                "benefitSummary": ["type": "string", "description": "一句话核心优惠摘要"],
                "conditions": ["type": "array", "description": "门槛与使用限制条件", "items": ["type": "string"]],
                "startTime": ["type": "string", "description": "原文开始时间 YYYY-MM-DD[ HH:mm]"],
                "expireTime": ["type": "string", "description": "原文截止时间 YYYY-MM-DD[ HH:mm]"],
                "rawTimeText": ["type": "string", "description": "原文时间片段"],
                "codesAndPassphrases": ["type": "array", "description": "原文纯券码或口令", "items": ["type": "string"]],
                "links": ["type": "array", "description": "原文精确活动 URL", "items": ["type": "string"]],
                "participationGuide": ["type": "string", "description": "一句话参与或领取路径"]
            ],
            "required": [
                "messageType", "isDeal", "offerKind", "recurrence", "recurrenceNote",
                "progressUnit", "targetValue", "tiersSummary", "rewardDescription", "payoutTiming",
                "isCompletionNotice", "completedCampaignHint", "confidence", "reason",
                "domain", "issuerName", "title", "benefitSummary", "conditions",
                "startTime", "expireTime", "rawTimeText", "codesAndPassphrases", "links",
                "participationGuide"
            ]
        ]
    }

    static func batchTriage() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "hits": [
                    "type": "array",
                    "description": "命中目标优惠的 <msg id=\"N\"> 整数编号数组，无命中则返回空数组",
                    "items": ["type": "integer"]
                ]
            ],
            "required": ["hits"]
        ]
    }

    static func singleTriage() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "isDeal": [
                    "type": "boolean",
                    "description": "是否疑似目标机构的真实优惠、礼遇或防过期提醒"
                ]
            ],
            "required": ["isDeal"]
        ]
    }

    static func offerSplit() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "cards": [
                    "type": "array",
                    "description": "识别出的独立优惠活动卡片列表；同一卡片内的 bullet 规则不要拆成多张",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "issuerName": [
                                "type": "string",
                                "description": "该卡片真正发起/出资的中文机构名（微信转发卡片以底部图标旁署名为准）"
                            ],
                            "title": [
                                "type": "string",
                                "description": "该卡片的完整活动标题"
                            ],
                            "details": [
                                "type": "string",
                                "description": "该卡片的全部门槛、优惠力度、名额、时间与链接细节"
                            ]
                        ],
                        "required": ["issuerName", "title", "details"]
                    ]
                ]
            ],
            "required": ["cards"]
        ]
    }

    static func duplicateVerdict() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "isSameOffer": [
                    "type": "boolean",
                    "description": "两条记录是否描述同一个优惠活动或同一份权益（拿不准时填 false）"
                ]
            ],
            "required": ["isSameOffer"]
        ]
    }

    static func progress() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "currentValue": [
                    "type": ["number", "null"],
                    "description": "当前已累计完成的金额或笔数（纯数字；页面未明确出现时填 null）"
                ],
                "targetValue": [
                    "type": ["number", "null"],
                    "description": "页面显示的达标目标数值（纯数字；未出现时填 null）"
                ],
                "isCompleted": [
                    "type": "boolean",
                    "description": "是否已明确显示已达标/已完成/可领奖，或 currentValue >= targetValue"
                ],
                "summaryNote": [
                    "type": "string",
                    "description": "一句简洁简体中文进度总结"
                ]
            ],
            "required": ["currentValue", "targetValue", "isCompleted", "summaryNote"]
        ]
    }

    static func mileageSnapshot() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "availableBalance": [
                    "type": ["number", "null"],
                    "description": "当前可用里程/积分总数（纯数字，严禁把卡号、年份、定级航段当成可用余额；无法确定填 null）"
                ],
                "qualifyingSegments": [
                    "type": ["number", "null"],
                    "description": "当前已累计定级航段数（纯数字，可含 0.5 小数；严禁把升级目标航段当成当前已完成航段；无法确定填 null）"
                ],
                "qualifyingMiles": [
                    "type": ["number", "null"],
                    "description": "当前已累计定级里程/升级积分/会籍积分（纯数字；无法确定填 null）"
                ],
                "tierName": [
                    "type": "string",
                    "description": "会员等级名称，如 普卡、银卡、金卡、白金卡，未知填空字符串"
                ],
                "expiringBatches": [
                    "type": "array",
                    "description": "即将到期里程批次列表，每项严格为 'YYYY-MM-DD:数量'（若只写年月如 2026年12月则取当月最后一天如 '2026-12-31:数量'）；无到期批次为空数组",
                    "items": ["type": "string"]
                ],
                "summaryNote": [
                    "type": "string",
                    "description": "一句简短简体中文摘要，说明识别到的里程余额、航段或到期批次"
                ]
            ],
            "required": ["availableBalance", "qualifyingSegments", "qualifyingMiles", "tierName", "expiringBatches", "summaryNote"]
        ]
    }

    /// Compact (~60 tokens) strict Stage-A StateRouter schema for Edge / LAN two-stage execution.
    public static func stateRouter() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["reject", "create_new", "merge_into", "progress_update", "complete_and_reward"]
                ],
                "targetAlias": [
                    "type": "string",
                    "description": "命中的已有活动编号 D1..D4，无则空字符串"
                ],
                "messageType": [
                    "type": "string",
                    "enum": [
                        "actionable_deal",
                        "card_or_limit_ad",
                        "enrollment_receipt",
                        "auto_credited_notice",
                        "insurance_or_wealth",
                        "other_noise"
                    ]
                ],
                "confidence": ["type": "number"],
                "reason": ["type": "string"]
            ],
            "required": ["action", "targetAlias", "messageType", "confidence", "reason"]
        ]
    }

    /// Narrow strict Stage-B schema for `.mergeInto` incremental delta extraction.
    public static func mergeDelta() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "updatedBenefitSummary": ["type": "string"],
                "additionalConditions": ["type": "array", "items": ["type": "string"]],
                "extendedExpireTime": ["type": "string"],
                "codesAndPassphrases": ["type": "array", "items": ["type": "string"]],
                "links": ["type": "array", "items": ["type": "string"]],
                "note": ["type": "string"]
            ],
            "required": ["updatedBenefitSummary", "additionalConditions", "extendedExpireTime", "codesAndPassphrases", "links", "note"]
        ]
    }

    /// Single-pass Cloud API schema combining state decision + typed payload in 1 HTTP roundtrip (0 extra RTT).
    public static func singlePassDecision() -> [String: Any] {
        var props = (extraction()["properties"] as? [String: Any]) ?? [:]
        props["action"] = [
            "type": "string",
            "enum": ["reject", "create_new", "merge_into", "progress_update", "complete_and_reward"]
        ]
        props["targetAlias"] = ["type": "string"]
        props["progressCurrentValue"] = ["type": ["number", "null"]]
        props["progressDelta"] = ["type": ["number", "null"]]
        props["progressTargetValue"] = ["type": ["number", "null"]]
        props["progressIsCompleted"] = ["type": "boolean"]
        props["progressNote"] = ["type": "string"]
        props["mergeNote"] = ["type": "string"]

        var req = (extraction()["required"] as? [String]) ?? []
        req.append(contentsOf: [
            "action", "targetAlias",
            "progressCurrentValue", "progressDelta", "progressTargetValue",
            "progressIsCompleted", "progressNote", "mergeNote"
        ])
        return [
            "type": "object",
            "additionalProperties": false,
            "properties": props,
            "required": req
        ]
    }

    /// Converts a standard JSON Schema into Gemini's OpenAPI 3.0 `responseSchema` subset
    /// (removes `additionalProperties` and converts `["number", "null"]` unions to `type: "number", nullable: true`).
    static func toGeminiSchema(_ node: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in node {
            if key == "additionalProperties" { continue }
            if key == "type", let arr = value as? [String] {
                let nonNull = arr.filter { $0 != "null" }
                out["type"] = nonNull.first ?? "string"
                if arr.contains("null") {
                    out["nullable"] = true
                }
            } else if let dict = value as? [String: Any] {
                out[key] = toGeminiSchema(dict)
            } else {
                out[key] = value
            }
        }
        return out
    }
}
