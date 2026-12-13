import Foundation
import ImageIO
import UniformTypeIdentifiers

/// JSON Schema factories compatible with Anthropic `output_config.format`, OpenAI `json_schema` (`strict: true`),
/// and (via `toGeminiSchema`) Gemini `responseSchema`.
enum CloudJSONSchemaSpec {
    /// Static field-semantics contract appended to Cloud/LAN system prompts so grammar-only OpenAI-compatible
    /// servers (such as oMLX, vLLM, llama.cpp, or LM Studio) that ignore `json_schema` `description` fields
    /// still follow the exact same field definitions as Apple FoundationModels `@Guide` annotations.
    static let extractionFieldGuidance: String = """
    【JSON 字段填写规范】
    - messageType：严格六选一（actionable_deal / card_or_limit_ad / enrollment_receipt / auto_credited_notice / insurance_or_wealth / other_noise）；isDeal 仅在 actionable_deal 时为 true，非目标优惠时其余字符串字段填空字符串、数组填空数组、targetValue 填 0。特别注意：活动达标/中奖后发来兑换码、券码，或提醒用户在截止日前登录 App 领取/兑换的奖励，必须填 actionable_deal（绝不是 auto_credited_notice）。
    - offerKind：campaign（需要报名/受邀、累计消费满X元或满X笔、多档阶梯、乘机满X次、每日/每周/每月周期循环、资产提升/排名赛等需追踪进度的任务）或 reward（已达标可领奖、已有兑换码/口令、直接点击领券、里程/券到期提醒，以及无报名/无累计/无周期的单笔消费/充值/还款即时满减、随机立减、即减或单笔直接返现）；非目标优惠填空字符串。
    - recurrence / recurrenceNote：仅 campaign 填写（one_time 一次性或单个具体月份 / daily / weekly / monthly，recurrenceNote 填周期补充如「每周五」「每月限1次」，one_time 或非 campaign 留空）。
    - progressUnit / targetValue：仅 campaign 填写（cny 满X元人民币 / usd 满X美元 / count 满X笔、次或航段 / points 累计X里程或积分 / checklist 无具体数值门槛且 targetValue=0）；严禁把奖励金额填入 targetValue。若任务以消费笔数或次数计数（如「满6笔（每笔满20元）」「每日满1笔（单笔满10元）」），progressUnit 必须填 count、targetValue 填笔数（如 6、1），不要把单笔最低金额或笔数×金额乘积当作门槛，单笔限制放入 conditions。
    - tiersSummary：存在多档位时填「数值:奖励」中文数组（如 ["5000:20元刷卡金", "20000:88元刷卡金"]），无则空数组。
    - rewardDescription / payoutTiming：仅 campaign 填写；rewardDescription 填达标后的奖励内容，payoutTiming 必须用简体中文原文描述发放时间或规则（如「次月15日前入账」「达标后7个工作日内发放」），严禁输出英文代号（如 next_month），未注明则留空。
    - isCompletionNotice / completedCampaignHint：若消息宣布用户某项活动已经达标、已完成目标或奖励已解锁并提醒领取/兑换（如「恭喜在XX活动中达标」「已完成目标」「奖励已解锁」），isCompletionNotice 必须填 true，completedCampaignHint 填达成的原活动名称或简称（如「月月刷」「暑期飞行挑战赛」）；否则填 false 与空字符串。
    - startTime / expireTime / rawTimeText：仅原文明确出现时填 YYYY-MM-DD 或 YYYY-MM-DD HH:mm 与原文时间片段，无则全部填空字符串，严禁填入基准时间。
    - codesAndPassphrases / links / participationGuide：codesAndPassphrases 仅填原文纯优惠码、兑换码或口令（不填 URL 和银行英文 Logo）；links 仅填原文或图片中的精确 URL（严禁编造）；participationGuide 用一句简明简体中文说明领取或参与入口。
    """

    static func extraction() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "messageType": [
                    "type": "string",
                    "description": "消息意图六选一：actionable_deal（目标机构出资且需用户行动的真实优惠/防过期提醒，含达标后发兑换码或需登录App领取的奖励）、card_or_limit_ad（办新卡/升级卡/提额/付息分期或借贷）、enrollment_receipt（纯已报名回执）、auto_credited_notice（仅限明确自动入账且无需任何操作/无需领取的通知）、insurance_or_wealth（保险/理财/基金）、other_noise（验证码/动账/账单/晒单/闲聊/常规积分抵现/非目标品牌促销）",
                    "enum": [
                        "actionable_deal",
                        "card_or_limit_ad",
                        "enrollment_receipt",
                        "auto_credited_notice",
                        "insurance_or_wealth",
                        "other_noise"
                    ]
                ],
                "isDeal": [
                    "type": "boolean",
                    "description": "仅当 messageType 为 actionable_deal 时为 true，否则 false"
                ],
                "offerKind": [
                    "type": "string",
                    "description": "二选一：需要报名/受邀、累计消费满X元或满X笔、多档阶梯、乘机满X次或每日/每周/每月周期循环达标填 campaign；已达标可领奖、已有券码/口令、直接点链接领券、里程/券到期提醒，以及无报名/无累计/无周期的单笔消费/充值/还款即减、随机立减或单笔直接返现填 reward；非目标优惠留空",
                    "enum": ["campaign", "reward", ""]
                ],
                "recurrence": [
                    "type": "string",
                    "description": "活动周期四选一：one_time（一次性或单个具体月份）、daily（每日）、weekly（每周）、monthly（每月/月月刷）；非 campaign 留空",
                    "enum": ["one_time", "daily", "weekly", "monthly", ""]
                ],
                "recurrenceNote": [
                    "type": "string",
                    "description": "周期补充说明（如「每周五」「每月限1次」），一次性活动或无说明留空"
                ],
                "progressUnit": [
                    "type": "string",
                    "description": "活动门槛单位五选一：cny（满X元人民币）、usd（满X美元）、count（满X笔/次/航段，如「满6笔每笔满20元」必选 count）、points（累计X里程/积分）、checklist（无具体数值门槛）；非 campaign 留空",
                    "enum": ["cny", "usd", "count", "points", "checklist", ""]
                ],
                "targetValue": [
                    "type": "number",
                    "description": "任务门槛数值（满20000元填20000；满6笔每笔满20元填6而非120或20；满1笔单笔满10元填1而非10）。严禁填奖励金额；非 campaign 或无数值门槛填 0"
                ],
                "tiersSummary": [
                    "type": "array",
                    "description": "多档位活动按「数值:奖励」格式填写（如 [\"5000:20元刷卡金\", \"20000:88元刷卡金\"]）；无多档位为空数组",
                    "items": ["type": "string"]
                ],
                "rewardDescription": [
                    "type": "string",
                    "description": "campaign 达标后的奖励内容（如「88元刷卡金」「30元微信立减金」）；非 campaign 留空"
                ],
                "payoutTiming": [
                    "type": "string",
                    "description": "奖励发放/入账时间或领取规则的简体中文描述（如「次月15日前入账」），严禁输出英文代号；原文未注明留空"
                ],
                "isCompletionNotice": [
                    "type": "boolean",
                    "description": "若消息宣布某项活动已经达标、完成目标或奖励已解锁并提醒领取/兑换，填 true，否则 false"
                ],
                "completedCampaignHint": [
                    "type": "string",
                    "description": "当 isCompletionNotice 为 true 时填写达成的原活动名称或简称（如「月月刷」「暑期飞行挑战赛」），否则留空"
                ],
                "confidence": [
                    "type": "number",
                    "description": "判定置信度 0.0 到 1.0"
                ],
                "reason": [
                    "type": "string",
                    "description": "一句话简体中文说明判定依据"
                ],
                "domain": [
                    "type": "string",
                    "description": "真实出资机构大类四选一（银行 / 卡组织 / 支付平台 / 航司）；银行通过支付渠道发放的活动归银行；非目标优惠留空",
                    "enum": ["银行", "卡组织", "支付平台", "航司", ""]
                ],
                "issuerName": [
                    "type": "string",
                    "description": "真正出资/发起活动的标准中文机构名（地方分行归并至总行，第三方代发归出资银行）"
                ],
                "title": [
                    "type": "string",
                    "description": "精炼简体中文标题（突出活动/权益名称与核心价值）"
                ],
                "benefitSummary": [
                    "type": "string",
                    "description": "一句话核心优惠力度摘要"
                ],
                "conditions": [
                    "type": "array",
                    "description": "门槛与使用限制条件列表（如单笔最低消费金额、限指定渠道等），无则空数组",
                    "items": ["type": "string"]
                ],
                "startTime": [
                    "type": "string",
                    "description": "仅原文明确出现开始/开抢时间时填 YYYY-MM-DD 或 YYYY-MM-DD HH:mm；无则空字符串"
                ],
                "expireTime": [
                    "type": "string",
                    "description": "仅原文明确出现截止日期、月份、日期区间或相对有效期时填 YYYY-MM-DD 或 YYYY-MM-DD HH:mm；无则空字符串，严禁填基准时间"
                ],
                "rawTimeText": [
                    "type": "string",
                    "description": "原文时间描述片段，无则空字符串"
                ],
                "codesAndPassphrases": [
                    "type": "array",
                    "description": "仅填原文纯优惠码、兑换码或口令（不填 URL，不填银行英文 Logo），无则空数组",
                    "items": ["type": "string"]
                ],
                "links": [
                    "type": "array",
                    "description": "原文或图片中出现的精确活动/领取 URL（严禁编造），无则空数组",
                    "items": ["type": "string"]
                ],
                "participationGuide": [
                    "type": "string",
                    "description": "一句话简明参与或领取路径，无则留空"
                ]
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

extension AIAnalyzerService {
    public struct CLICloudAPIKeyPlan: Equatable, Sendable {
        public let shouldSetSkipKeychainLAN: Bool
        public let resolvedAPIKeyToCache: String?
        public let errorMessage: String?

        public init(
            shouldSetSkipKeychainLAN: Bool,
            resolvedAPIKeyToCache: String?,
            errorMessage: String?
        ) {
            self.shouldSetSkipKeychainLAN = shouldSetSkipKeychainLAN
            self.resolvedAPIKeyToCache = resolvedAPIKeyToCache
            self.errorMessage = errorMessage
        }
    }

    /// Plans how CLI tools (`DealRadarEval`, `DealRadarOps`) resolve Cloud/LAN API keys before running
    /// batch/concurrent loops. Defaults local/LAN OpenAI-compatible endpoints to skip macOS Login Keychain
    /// (since SwiftPM CLI binaries are ad-hoc signed and have a different code identity from `DealRadar.app`),
    /// and pre-resolves public cloud Keychain items at most once to prevent repeated password prompts.
    public static func prepareCLICloudAPIKeyPlan(
        settings: AppSettings,
        cliAPIKey: String? = nil,
        isOfflineReplay: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> CLICloudAPIKeyPlan {
        guard settings.aiEngineMode == .cloudAPI, !isOfflineReplay else {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        if let trimmedCLI = cliAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedCLI.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: trimmedCLI, errorMessage: nil)
        }

        if let existingEnvKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existingEnvKey.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        var effectiveEnv = environment
        let shouldSetSkipLAN = (environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == nil)
        if shouldSetSkipLAN {
            effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] = "1"
        }

        let isLANOpenAICompat = settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint
        if isLANOpenAICompat && effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        let loaded = resolveCloudAPIKey(
            for: settings,
            environment: effectiveEnv,
            keychainLoader: keychainLoader
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if loaded.isEmpty && !isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: "Missing API key for cloud provider '\(settings.cloudProvider.rawValue)'. Pass --api-key <key> or set DEALRADAR_API_KEY (or save it in Keychain)."
            )
        }

        if loaded.isEmpty && isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: true,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        return CLICloudAPIKeyPlan(
            shouldSetSkipKeychainLAN: shouldSetSkipLAN,
            resolvedAPIKeyToCache: loaded,
            errorMessage: nil
        )
    }

    /// Applies a `CLICloudAPIKeyPlan` to the current process environment (must be called before spawning workers).
    public static func applyCLICloudAPIKeyPlan(_ plan: CLICloudAPIKeyPlan) {
        if plan.shouldSetSkipKeychainLAN {
            setenv("DEALRADAR_SKIP_KEYCHAIN_LAN", "1", 1)
        }
        if let cachedKey = plan.resolvedAPIKeyToCache {
            setenv("DEALRADAR_API_KEY", cachedKey, 1)
        }
    }

    public static func resolveCloudAPIKey(
        for settings: AppSettings,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> String {
        if let explicitKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitKey.isEmpty {
            return explicitKey
        }
        if settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint,
           environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return (environment["DEALRADAR_LAN_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return keychainLoader(settings.cloudProvider)
    }

    // MARK: - Cloud / LAN AI Connection & Triage

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先填写 API Key"])
        }
        let sample = DealAnalysisInput(
            sender: "95555",
            text: "【招商银行】满100减30信用卡立减活动，今晚23:59截止，优惠码 CMB30",
            receivedAt: Date(),
            sourceKind: .manualPaste
        )
        let result = try await analyzeWithCloudAPI(
            input: sample,
            ocrText: "",
            detectedQRCodes: [],
            settings: settings,
            overrideKey: trimmedKey
        )
        return "连接成功（\(result.providerName)）"
    }

    /// Formats messages into XML-fenced `<msg>` blocks so internal newlines or numeric prefixes inside an SMS
    /// can never corrupt batch index alignment or inject prompt instructions.
    static func formatFencedBatchMessages(_ items: [(sender: String, text: String)]) -> String {
        items.enumerated().map { idx, item in
            let cleanText = item.text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let senderAttr: String
            if !item.sender.isEmpty {
                let escapedSender = item.sender.replacingOccurrences(of: "\"", with: "")
                if let grounded = IssuerRegistry.matchSenderShortcode(item.sender) {
                    senderAttr = " sender=\"\(escapedSender)\" issuer_hint=\"\(grounded.canonicalName)\""
                } else {
                    senderAttr = " sender=\"\(escapedSender)\""
                }
            } else {
                senderAttr = ""
            }
            return "<msg id=\"\(idx + 1)\"\(senderAttr)>\(cleanText)</msg>"
        }.joined(separator: "\n")
    }

    /// Compact batch Stage-1 triage for Cloud / LAN AI APIs (`{"hits":[2,5]}`).
    /// Returns only hit indices (~1.5 output tokens/msg instead of ~10) for 2-3x faster throughput,
    /// while falling back per item if the batch call fails or returns malformed JSON.
    public func triageChunkWithCloudAPI(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithCloudAPI(
            items: texts.map { (sender: "", text: $0) },
            settings: settings
        )
    }

    /// Sender-aware batch Stage-1 triage for Cloud / LAN AI APIs preserving official bank shortcodes.
    public func triageChunkWithCloudAPI(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithCloudAPIDiagnostics(items: items, settings: settings).results
    }

    public func triageChunkWithCloudAPIDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> TriageChunkOutcome {
        guard !items.isEmpty else { return TriageChunkOutcome(results: []) }

        // Deterministic pre-filter: pure transaction/balance alerts skip Stage-1 Cloud API calls entirely.
        var (finalResults, llmIndices, llmItems) = Self.partitionPureTransactionTriageItems(items)
        if llmItems.isEmpty {
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            for idx in llmIndices { finalResults[idx] = .failure(err) }
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .failure(err) })
        }

        if llmItems.count == 1 {
            let singleBody = Self.formatFencedBatchMessages(llmItems)
            finalResults[llmIndices[0]] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        // Keep system prompt static across batches of the same chunk size so prompt caching stays warm.
        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        用户消息中包含若干条 `<msg id="N">...</msg>` 标签封装的独立短信，请逐条独立判断。
        只返回命中目标优惠的 id 整数数组（全部非目标优惠时返回空数组 []）。严格只输出合法 JSON 对象：
        {"hits": [2, 5]}
        """
        let userText = "<messages count=\"\(llmItems.count)\">\n\(Self.formatFencedBatchMessages(llmItems))\n</messages>"

        do {
            let raw = try await invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: [],
                maxTokens: max(128, llmItems.count * 10),
                schemaName: "batch_triage",
                jsonSchema: CloudJSONSchemaSpec.batchTriage()
            )
            let payload = try decodeJSONWithQuoteRepair(CloudBatchTriagePayload.self, from: raw)
            if let hits = payload.hits {
                let hitSet = Set(hits.filter { $0 >= 1 && $0 <= llmItems.count })
                for (pos, origIdx) in llmIndices.enumerated() {
                    finalResults[origIdx] = .success(hitSet.contains(pos + 1))
                }
                return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
            }
            if let mappedItems = payload.items {
                var mapped: [Int: Bool] = [:]
                for item in mappedItems where item.id >= 1 && item.id <= llmItems.count {
                    mapped[item.id] = item.isDeal
                }
                var fallbackItems = 0
                for (pos, origIdx) in llmIndices.enumerated() {
                    if let verdict = mapped[pos + 1] {
                        finalResults[origIdx] = .success(verdict)
                    } else {
                        fallbackItems += 1
                        let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                        finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
                    }
                }
                return TriageChunkOutcome(
                    results: finalResults.map { $0 ?? .success(false) },
                    batchDidFallback: fallbackItems > 0,
                    fallbackItemCount: fallbackItems
                )
            }
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "批量快筛缺少 hits 字段"])
        } catch {
            for (pos, origIdx) in llmIndices.enumerated() {
                let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: true,
                fallbackItemCount: llmItems.count
            )
        }
    }

    private func singleTriageWithCloudAPI(
        text: String,
        apiKey: String,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        严格只返回合法 JSON：{"isDeal": true} 或 {"isDeal": false}
        """
        do {
            let payload: CloudSingleTriagePayload = try await withRetry(maxAttempts: 3) {
                let raw = try await self.invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: text,
                    imageURLs: [],
                    maxTokens: 64,
                    schemaName: "single_triage",
                    jsonSchema: CloudJSONSchemaSpec.singleTriage()
                )
                return try self.decodeJSONWithQuoteRepair(CloudSingleTriagePayload.self, from: raw)
            }
            return .success(payload.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - User-Configured Cloud AI APIs

    /// Evaluates whether a Cloud/LAN extraction verdict is actionable using the canonical intent taxonomy.
    /// Rejects explicit exclusion types while tolerating models that emit `"reward"` or `"campaign"` in `messageType`.
    static func isActionableCloudVerdict(isDeal: Bool, messageType: String?) -> Bool {
        guard isDeal else { return false }
        if let canonical = CanonicalMessageIntent.fromCloudMessageType(messageType) {
            return canonical.isActionable
        }
        return true
    }

    func analyzeWithCloudAPI(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts? = nil,
        settings: AppSettings,
        overrideKey: String? = nil
    ) async throws -> DealAnalysisResult {
        let apiKey = overrideKey ?? Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        // Static System Prompt (zero per-message timestamps/feedback -> maximizes Anthropic, OpenAI, and oMLX prefix cache hits).
        let staticSystemPrompt = """
        \(buildStaticSystemInstructions(settings: settings))

        \(CloudJSONSchemaSpec.extractionFieldGuidance)

        严格只返回符合指定 Schema 的合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」）。
        """
        // Volatile per-message anchorDate, feedbackExamples, userHint, OCR, and QR codes go in XML-fenced User Role.
        let resolvedFacts = facts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let userPrompt = buildCloudUserPromptBody(input: input, ocrText: resolvedFacts.ocrWithQR, facts: resolvedFacts)

        var payload: CloudExtractionPayload = try await withRetry(maxAttempts: 3) {
            let rawJSONString = try await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: userPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: CloudJSONSchemaSpec.extraction()
            )
            return try self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        var payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)

        // Completion-reward recall hardening: quantized KV caches (e.g. 4-bit TurboQuant) occasionally misfile
        // an explicit campaign-completion reward carrying a redemption code or manual claim deadline as
        // `auto_credited_notice`. Run a single focused verification pass only on that exact contradiction.
        if !effectiveIsDeal && Self.isUnmistakableCompletionRewardWithManualAction(
            sender: input.sender,
            sourceText: "\(input.text)\n\(resolvedFacts.ocrWithQR)"
        ) {
            let verificationPrompt = """
            \(userPrompt)

            <verification_note>
            请重新核对：原文包含活动达标后发来的兑换码/券码或限时主动领取/兑换提示，且未声明自动入账无需操作。此类达标领奖通知不属于 auto_credited_notice；若确需用户主动领取或凭码兑换，请判为 actionable_deal（isDeal=true、offerKind=reward、isCompletionNotice=true）并完整提取优惠码、原活动简称与截止时间。
            </verification_note>
            """
            if let retriedRaw = try? await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: verificationPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: CloudJSONSchemaSpec.extraction()
            ),
               let retriedPayload = try? self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: retriedRaw) {
                payload = retriedPayload
                payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)
            }
        }
        let rawReason = payload.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedReason: String = {
            if !rawReason.isEmpty { return rawReason }
            if !effectiveIsDeal && !payloadType.isEmpty {
                return "AI 归类为非目标优惠类型（\(payloadType)）"
            }
            return rawReason
        }()

        let providerLabel = settings.isLocalOrLANEndpoint
            ? "局域网 AI · \(settings.cloudModel)"
            : "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"

        return finalizeResult(
            isDeal: effectiveIsDeal,
            offerKindRaw: payload.offerKind ?? "reward",
            recurrenceRaw: payload.recurrence ?? "one_time",
            recurrenceNote: payload.recurrenceNote ?? "",
            progressUnitRaw: payload.progressUnit ?? "checklist",
            targetValue: payload.targetValue ?? 0,
            tiersSummary: payload.tiersSummary ?? [],
            rewardDescription: payload.rewardDescription ?? "",
            payoutTiming: payload.payoutTiming ?? "",
            isCompletionNotice: payload.isCompletionNotice ?? false,
            completedCampaignHint: payload.completedCampaignHint ?? "",
            confidence: payload.confidence ?? 0.85,
            reason: resolvedReason,
            domainRaw: payload.domain ?? "",
            issuerRaw: payload.issuerName ?? "",
            title: payload.title ?? "",
            benefitSummary: payload.benefitSummary ?? "",
            conditions: payload.conditions ?? [],
            startTimeRaw: payload.startTime ?? "",
            expireTimeRaw: payload.expireTime ?? "",
            rawTimeText: payload.rawTimeText ?? "",
            codes: payload.codesAndPassphrases ?? [],
            links: payload.links ?? [],
            participationGuide: payload.participationGuide ?? "",
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: providerLabel,
            precomputedFacts: resolvedFacts
        )
    }

    func splitOffersWithCloudAPI(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String]) {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return ([], [])
        }
        let jsonPrompt = """
        \(splitInstructions)
        严格只返回合法 JSON 对象，字符串值内不要出现英文双引号 "：
        {"cards": [{"issuerName": "中国农业银行", "title": "活动1完整标题", "details": "该卡片的全部门槛、名额、时间，以及逐字保留的原始网址 https://...、兑换码或口令"}]}
        """
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 1024,
            schemaName: "offer_split",
            jsonSchema: CloudJSONSchemaSpec.offerSplit()
        )
        let payload = try decodeJSONWithQuoteRepair(CloudOfferSplitPayload.self, from: raw)
        if let cards = payload.cards, !cards.isEmpty {
            return (cards.map { ($0.issuerName ?? "", $0.title ?? "", $0.details ?? "") }, [])
        }
        let segs = (payload.segments ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 8 }
        return ([], segs.count >= 2 ? segs : [])
    }

    func judgeSameOfferWithCloudAPI(
        instructions: String,
        prompt: String,
        settings: AppSettings
    ) async throws -> Bool {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return false
        }
        struct VerdictJSON: Decodable { let isSameOffer: Bool }
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: "\(instructions)\n严格只返回合法 JSON：{\"isSameOffer\": true} 或 {\"isSameOffer\": false}",
            userText: prompt,
            imageURLs: [],
            maxTokens: 64,
            schemaName: "duplicate_verdict",
            jsonSchema: CloudJSONSchemaSpec.duplicateVerdict()
        )
        return try decodeJSONWithQuoteRepair(VerdictJSON.self, from: raw).isSameOffer
    }

    func analyzeProgressWithCloudAPI(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先配置云端 API Key"])
        }
        let jsonPrompt = """
        \(instructions)
        严格只返回合法 JSON：{"currentValue": 数字或null, "targetValue": 数字或null, "isCompleted": true/false, "summaryNote": "简短总结"}
        """
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 384,
            schemaName: "progress_extraction",
            jsonSchema: CloudJSONSchemaSpec.progress()
        )
        let payload = try decodeJSONWithQuoteRepair(CloudProgressPayload.self, from: raw)
        return ProgressUpdateResult(
            currentValue: payload.currentValue.flatMap { $0 >= 0 ? $0 : nil },
            targetValue: payload.targetValue.flatMap { $0 > 0 ? $0 : nil },
            isCompleted: payload.isCompleted ?? false,
            summaryNote: payload.summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ocrText: ocrText
        )
    }

    // MARK: - Provider Dispatch & HTTP Transports

    func invokeCloudProvider(
        settings: AppSettings,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        // When configured for text-only upstream (`ocrTextOnlyToCloud`), skip sending raw images (OCR + QR text
        // is already embedded in `userText`) so LAN/text-only servers avoid wasted HTTP 400 vision roundtrips.
        let effectiveImageURLs: [URL] = (settings.cloudVisionStrategy == .ocrTextOnlyToCloud) ? [] : imageURLs
        switch settings.cloudProvider {
        case .openAICompatible:
            return try await callOpenAICompatible(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                isLocalOrLAN: settings.isLocalOrLANEndpoint,
                maxTokens: maxTokens,
                schemaName: schemaName,
                jsonSchema: jsonSchema
            )
        case .anthropic:
            return try await callAnthropic(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                maxTokens: maxTokens,
                jsonSchema: jsonSchema
            )
        case .gemini:
            return try await callGemini(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                maxTokens: maxTokens,
                jsonSchema: jsonSchema
            )
        }
    }

    /// Optional thinking/effort configuration for OpenAI-compatible local/LAN servers (e.g. oMLX).
    /// Defaults to thinking disabled (`enable_thinking: false` + strict `json_schema`).
    struct OpenAIThinkingOptions: Sendable, Equatable {
        let reasoningEffort: String?
        let thinkingBudget: Int?

        var isThinkingEnabled: Bool {
            if let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !effort.isEmpty, effort != "off", effort != "none" {
                return true
            }
            if let budget = thinkingBudget, budget > 0 {
                return true
            }
            return false
        }

        static func fromEnvironment() -> OpenAIThinkingOptions {
            let env = ProcessInfo.processInfo.environment
            let effort = env["DEALRADAR_OPENAI_REASONING_EFFORT"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let budget = env["DEALRADAR_OPENAI_THINKING_BUDGET"]
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return OpenAIThinkingOptions(
                reasoningEffort: (effort?.isEmpty == false) ? effort : nil,
                thinkingBudget: budget
            )
        }
    }

    /// Builds the OpenAI-compatible request body (exposed internally for unit testing).
    static func buildOpenAICompatibleBody(
        model: String,
        systemPrompt: String,
        userPayload: Any,
        maxTokens: Int,
        isLocalOrLAN: Bool,
        responseFormatMode: OpenAIResponseFormatMode,
        schemaName: String?,
        jsonSchema: [String: Any]?,
        includeQwenNoThinking: Bool,
        thinkingOptions: OpenAIThinkingOptions = OpenAIThinkingOptions(reasoningEffort: nil, thinkingBudget: nil)
    ) -> [String: Any] {
        let thinkingActive = isLocalOrLAN && thinkingOptions.isThinkingEnabled
        let effectiveSystemPrompt: String = {
            guard responseFormatMode == .plain,
                  let required = jsonSchema?["required"] as? [String],
                  !required.isEmpty else {
                return systemPrompt
            }
            return "\(systemPrompt)\nJSON 顶层必须严格包含以下精确英文键名：\(required.joined(separator: ", "))"
        }()

        let effectiveMaxTokens: Int = {
            guard thinkingActive else { return maxTokens }
            let effort = thinkingOptions.reasoningEffort ?? ""
            if effort == "xhigh" {
                return max(maxTokens, 6144)
            }
            if let budget = thinkingOptions.thinkingBudget, budget > 0 {
                return max(maxTokens, budget + max(maxTokens, 1536) + 512)
            }
            return max(maxTokens, 4096)
        }()

        var body: [String: Any] = [
            "model": model,
            "max_tokens": effectiveMaxTokens,
            "temperature": (responseFormatMode == .plain && !thinkingActive) ? 0.1 : 0,
            "messages": [
                ["role": "system", "content": effectiveSystemPrompt],
                ["role": "user", "content": userPayload]
            ]
        ]
        switch responseFormatMode {
        case .strictSchema:
            if let schemaName, let jsonSchema {
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": [
                        "name": schemaName,
                        "strict": true,
                        "schema": jsonSchema
                    ]
                ]
            } else {
                body["response_format"] = ["type": "json_object"]
            }
        case .jsonObject:
            body["response_format"] = ["type": "json_object"]
        case .plain:
            break
        }
        if thinkingActive {
            body["chat_template_kwargs"] = ["enable_thinking": true]
            if let effort = thinkingOptions.reasoningEffort,
               effort != "on", effort != "off", effort != "none" {
                body["reasoning_effort"] = effort
            }
            if let budget = thinkingOptions.thinkingBudget, budget > 0 {
                body["thinking_budget"] = budget
            }
        } else if includeQwenNoThinking && isLocalOrLAN && model.lowercased().contains("qwen") {
            // Only send Qwen-specific `chat_template_kwargs` on local/LAN endpoints running a Qwen model,
            // avoiding HTTP 400 rejections on strict OpenAI-compatible proxies (LiteLLM, LM Studio, Ollama, etc.).
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return body
    }

    enum OpenAIResponseFormatMode {
        case strictSchema
        case jsonObject
        case plain
    }

    private func callOpenAICompatible(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        isLocalOrLAN: Bool,
        maxTokens: Int = 1536,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        let normalizedImages: [(mimeType: String, base64: String)] = imageURLs.prefix(3).compactMap {
            Self.encodeImageForCloudVision(at: $0)
        }

        let thinkingOptions = Self.OpenAIThinkingOptions.fromEnvironment()
        let thinkingActive = isLocalOrLAN && thinkingOptions.isThinkingEnabled

        func sendRequest(
            includeImages: Bool,
            formatMode: OpenAIResponseFormatMode,
            includeQwenNoThinking: Bool
        ) async throws -> (Data, URLResponse) {
            let userPayload: Any
            if includeImages && !normalizedImages.isEmpty {
                var blocks: [[String: Any]] = [["type": "text", "text": userText]]
                for img in normalizedImages {
                    blocks.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64)"]
                    ])
                }
                userPayload = blocks
            } else {
                userPayload = userText
            }

            let body = Self.buildOpenAICompatibleBody(
                model: model,
                systemPrompt: systemPrompt,
                userPayload: userPayload,
                maxTokens: maxTokens,
                isLocalOrLAN: isLocalOrLAN,
                responseFormatMode: formatMode,
                schemaName: schemaName,
                jsonSchema: jsonSchema,
                includeQwenNoThinking: includeQwenNoThinking,
                thinkingOptions: thinkingOptions
            )

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = thinkingActive ? 240 : 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await cloudURLSession.data(for: request)
        }

        var includeImages = !normalizedImages.isEmpty
        // When thinking is enabled on local/LAN oMLX, omit `response_format` because oMLX's xgrammar
        // otherwise suppresses `<think>` tokens unless a model-specific reasoning_parser is configured.
        var formatMode: OpenAIResponseFormatMode = thinkingActive
            ? .plain
            : ((schemaName != nil && jsonSchema != nil) ? .strictSchema : .jsonObject)
        var includeQwen = !thinkingActive

        var (data, response) = try await sendRequest(
            includeImages: includeImages,
            formatMode: formatMode,
            includeQwenNoThinking: includeQwen
        )
        // 1. If a text-only LAN server rejects `image_url`, seamlessly retry with local OCR text only.
        if includeImages, let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 422 {
            includeImages = false
            (data, response) = try await sendRequest(
                includeImages: false,
                formatMode: formatMode,
                includeQwenNoThinking: includeQwen
            )
        }
        // 2. If server rejects `json_schema` or `chat_template_kwargs`, downgrade to `json_object` without custom kwargs.
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422 || http.statusCode == 502),
           formatMode == .strictSchema || includeQwen {
            formatMode = .jsonObject
            includeQwen = false
            (data, response) = try await sendRequest(
                includeImages: includeImages,
                formatMode: .jsonObject,
                includeQwenNoThinking: false
            )
        }
        // 3. Final fallback: plain text JSON without `response_format`.
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422 || http.statusCode == 502) {
            (data, response) = try await sendRequest(
                includeImages: includeImages,
                formatMode: .plain,
                includeQwenNoThinking: false
            )
        }
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 OpenAI 兼容接口响应"])
        }
        return content
    }

    /// Builds the Anthropic Messages API body using `output_config.format` (native structured outputs),
    /// `output_config.effort = "low"`, and ephemeral prompt caching on the static system prompt.
    /// Does NOT send `temperature`/`top_p` or forced `tool_choice` (rejected with 400 on Claude 5/5.5 models).
    static func buildAnthropicRequestBody(
        model: String,
        systemPrompt: String,
        contentBlocks: [[String: Any]],
        maxTokens: Int,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        var outputConfig: [String: Any] = [
            "effort": "low"
        ]
        if let jsonSchema {
            outputConfig["format"] = [
                "type": "json_schema",
                "schema": jsonSchema
            ]
        }

        return [
            "model": model,
            // Provide sufficient headroom alongside adaptive thinking so structured JSON is never clipped.
            "max_tokens": max(maxTokens, 2048),
            "output_config": outputConfig,
            "system": [
                [
                    "type": "text",
                    "text": systemPrompt,
                    "cache_control": ["type": "ephemeral"]
                ]
            ],
            "messages": [
                ["role": "user", "content": contentBlocks]
            ]
        ]
    }

    private func callAnthropic(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1536,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/v1/messages") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Anthropic Base URL"])
        }

        var contentBlocks: [[String: Any]] = []
        for imageURL in imageURLs.prefix(3) {
            if let img = Self.encodeImageForCloudVision(at: imageURL) {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": img.mimeType,
                        "data": img.base64
                    ]
                ])
            }
        }
        contentBlocks.append(["type": "text", "text": userText])

        let body = Self.buildAnthropicRequestBody(
            model: model,
            systemPrompt: systemPrompt,
            contentBlocks: contentBlocks,
            maxTokens: maxTokens,
            jsonSchema: jsonSchema
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 响应"])
        }
        if let stopReason = root["stop_reason"] as? String {
            if stopReason == "refusal" {
                throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "Anthropic 模型拒绝处理该消息内容（stop_reason=refusal）"])
            }
            if stopReason == "max_tokens" {
                throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "Anthropic 响应因 max_tokens 被截断"])
            }
        }
        guard let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 文本内容"])
        }
        return text
    }

    /// Builds the Gemini `generateContent` request body with `maxOutputTokens`, deterministic `temperature: 0`,
    /// and OpenAPI-compatible `responseSchema` (exposed internally for unit testing).
    static func buildGeminiRequestBody(
        systemPrompt: String,
        parts: [[String: Any]],
        maxTokens: Int,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        var generationConfig: [String: Any] = [
            "responseMimeType": "application/json",
            "maxOutputTokens": maxTokens,
            "temperature": 0
        ]
        if let jsonSchema {
            generationConfig["responseSchema"] = CloudJSONSchemaSpec.toGeminiSchema(jsonSchema)
        }
        return [
            "system_instruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generationConfig
        ]
    }

    private func callGemini(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1536,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        guard let url = Self.buildGeminiEndpointURL(baseURL: baseURL, model: model) else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Gemini URL"])
        }

        var parts: [[String: Any]] = [["text": userText]]
        for imageURL in imageURLs.prefix(3) {
            if let img = Self.encodeImageForCloudVision(at: imageURL) {
                parts.append([
                    "inline_data": [
                        "mime_type": img.mimeType,
                        "data": img.base64
                    ]
                ])
            }
        }

        let body = Self.buildGeminiRequestBody(
            systemPrompt: systemPrompt,
            parts: parts,
            maxTokens: maxTokens,
            jsonSchema: jsonSchema
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let responseParts = content["parts"] as? [[String: Any]],
              let text = responseParts.first?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Gemini API 响应"])
        }
        return text
    }

    /// Builds the Gemini REST endpoint URL without embedding the API key in the query string.
    public static func buildGeminiEndpointURL(baseURL: String, model: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/v1beta/models/\(model):generateContent")
    }

    // MARK: - Cloud Vision Image Normalization

    /// Normalizes any local image (including HEIC, HEIF, TIFF, PNG, WebP, JPEG) by applying EXIF orientation,
    /// downscaling the longest edge to `maxPixelDimension` (default 1568px), and encoding as compact JPEG
    /// so Cloud Vision APIs never reject HEIC/TIFF or exceed the 5 MB image ceiling.
    static func encodeImageForCloudVision(
        at url: URL,
        maxPixelDimension: Int = 1568,
        jpegQuality: Double = 0.82
    ) -> (mimeType: String, base64: String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ]
        CGImageDestinationAddImage(destination, cgImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return ("image/jpeg", (mutableData as Data).base64EncodedString())
    }

    // MARK: - JSON Quote Repair, Retry & HTTP Utilities

    private func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    func decodeJSONWithQuoteRepair<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        let cleaned = extractJSONObject(from: raw)
        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "API 返回了无效的 UTF-8 内容"])
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let repaired = Self.repairUnescapedQuotesInJSON(cleaned)
            guard repaired != cleaned, let repairedData = repaired.data(using: .utf8) else {
                throw error
            }
            return try JSONDecoder().decode(type, from: repairedData)
        }
    }

    /// Escapes unescaped ASCII double quotes that LLMs occasionally emit inside JSON string values
    /// (for example when rewriting Chinese quotes “我的” into `"我的"` inside `"participationGuide"`).
    public static func repairUnescapedQuotesInJSON(_ json: String) -> String {
        let chars = Array(json)
        let count = chars.count
        var output = String()
        output.reserveCapacity(count + 16)

        enum Container { case object, array }
        var stack: [Container] = []
        var expectingKey = false
        var inString = false
        var currentStringIsKey = false
        var escaped = false

        func nextNonWhitespaceIndex(after idx: Int) -> Int? {
            var j = idx + 1
            while j < count {
                let ch = chars[j]
                if ch != " " && ch != "\t" && ch != "\r" && ch != "\n" {
                    return j
                }
                j += 1
            }
            return nil
        }

        func isValidJSONValueStart(_ ch: Character) -> Bool {
            ch == "\"" || ch == "{" || ch == "[" || ch == "-" || ch == "t" || ch == "f" || ch == "n" || (ch >= "0" && ch <= "9")
        }

        for i in 0..<count {
            let ch = chars[i]
            if inString {
                if escaped {
                    output.append(ch)
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    output.append(ch)
                    escaped = true
                    continue
                }
                if ch == "\n" {
                    output.append("\\n")
                    continue
                }
                if ch == "\r" {
                    continue
                }
                if ch == "\"" {
                    var isClosingQuote = false
                    if let nextIdx = nextNonWhitespaceIndex(after: i) {
                        let nextCh = chars[nextIdx]
                        if currentStringIsKey {
                            isClosingQuote = (nextCh == ":")
                        } else if nextCh == "}" || nextCh == "]" {
                            isClosingQuote = true
                        } else if nextCh == "," {
                            if let afterCommaIdx = nextNonWhitespaceIndex(after: nextIdx) {
                                let afterCommaCh = chars[afterCommaIdx]
                                if stack.last == .object {
                                    isClosingQuote = (afterCommaCh == "\"")
                                } else {
                                    isClosingQuote = isValidJSONValueStart(afterCommaCh)
                                }
                            }
                        }
                    } else {
                        isClosingQuote = true
                    }

                    if isClosingQuote {
                        output.append(ch)
                        inString = false
                        currentStringIsKey = false
                    } else {
                        output.append("\\\"")
                    }
                } else {
                    output.append(ch)
                }
            } else {
                output.append(ch)
                switch ch {
                case "{":
                    stack.append(.object)
                    expectingKey = true
                case "[":
                    stack.append(.array)
                    expectingKey = false
                case "}", "]":
                    _ = stack.popLast()
                    expectingKey = false
                case ":":
                    expectingKey = false
                case ",":
                    expectingKey = (stack.last == .object)
                case "\"":
                    inString = true
                    currentStringIsKey = expectingKey
                    expectingKey = false
                default:
                    break
                }
            }
        }
        return output
    }

    /// Retries transient API timeouts, 429/5xx HTTP failures, and malformed JSON responses with jittered
    /// exponential backoff while immediately honoring `Task` cancellation.
    private func withRetry<T>(
        maxAttempts: Int = 3,
        baseDelayNanoseconds: UInt64 = 800_000_000,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch {
                lastError = error
                if attempt == attempts || !shouldRetry(error) {
                    throw error
                }
                let expDelay = baseDelayNanoseconds * UInt64(1 << (attempt - 1))
                // Apply ±25% jitter to prevent synchronized 429 thundering herds across concurrent workers.
                let jitterFactor = Double.random(in: 0.75...1.25)
                let jitteredDelay = UInt64(Double(expDelay) * jitterFactor)
                try await Task.sleep(nanoseconds: jitteredDelay)
            }
        }
        throw lastError ?? NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "未知重试错误"])
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        // Do not retry auth/config/refusal errors (400/401/403/404/422/501).
        if nsError.domain == "DealRadar.AI", [400, 401, 403, 404, 422, 501, 503].contains(nsError.code) {
            return nsError.code == 503
        }
        return true
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let rawSnippet = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            let safeSnippet = Self.scrubSecretsFromErrorSnippet(String(rawSnippet))
            let hint: String
            switch http.statusCode {
            case 401, 403: hint = "API Key 无效或无权限（HTTP \(http.statusCode)）"
            case 429: hint = "API 请求频率或额度超限（HTTP 429）"
            default: hint = "API 请求失败（HTTP \(http.statusCode)）：\(safeSnippet)"
            }
            throw NSError(domain: "DealRadar.AI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: hint])
        }
    }

    private static func scrubSecretsFromErrorSnippet(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:sk-[A-Za-z0-9_\-]{12,}|Bearer\s+[A-Za-z0-9_\-\.]{12,}|AIza[0-9A-Za-z_\-]{20,})"#
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[REDACTED_KEY]")
    }
}
