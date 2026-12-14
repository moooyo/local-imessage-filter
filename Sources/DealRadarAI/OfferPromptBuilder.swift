import Foundation

/// Pure static prompt assembly helpers shared across Edge Apple FM and Cloud/LAN backends.
public enum OfferPromptBuilder {
    // MARK: - Prompting

    public static func buildTriageInstructions(
        settings: AppSettings,
        channelProfile: ChannelProfile = .manual
    ) -> String {
        let enabled = settings.enabledDomains.map { domain -> String in
            switch domain {
            case .bank: "各大商业银行（信用卡与借记卡）"
            case .cardNetwork: "国际与国内卡组织（美国运通/Visa/万事达/JCB/中国银联）"
            case .payment: "各类支付平台与支付渠道（微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay/华为支付/数字人民币等）"
            case .airline: "各大航空公司"
            }
        }.joined(separator: "、")

        let channelContextLead: String = switch channelProfile {
        case .sms:
            "请基于用户本质价值做第一性原理判断（中英文短信均适用，含 0 息免息叠加立减、航司刷卡累计/加赠里程、提额送礼、个人养老金缴存立减金、高价值积分换年费/贵宾厅/酒店房晚/机票）。"
        case .wechatSubscription:
            "请基于用户本质价值做第一性原理判断（当前为微信官方订阅号/公众号推送，发件人官方号名可作为机构线索，中英文均适用，含个人养老金缴存立减金与高价值积分换核心权益）。"
        case .wechatGroup, .manual:
            "请基于用户本质价值做第一性原理判断（中英文消息均适用，含微信群友口语简写如「浦发抖音还款3000-20」「华夏xyk领2次」「中行汽车卡领30加油券」「工行满100减20」、0 息免息叠加立减、航司刷卡累计/加赠里程、提额送礼、个人养老金缴存立减金、高价值积分换年费/贵宾厅/酒店房晚/机票）。"
        }

        let extraExclusion: String = switch channelProfile {
        case .sms:
            "补充排除：无具体银行/航司署名的陌生积分清零钓鱼短信，以及非目标机构促销（酒店/票务/铁路/外卖/电商商城/快递/打车/政务/运营商广告）。"
        case .wechatSubscription:
            "补充排除：纯品牌资讯/科普公告软文，以及非目标机构促销（酒店/票务/铁路/电商零售/外卖/运营商广告）。"
        case .wechatGroup, .manual:
            "补充排除：纯闲聊提问（「我也不显示」「真羡慕」）、无具体目标机构的群内泛福利水贴、灰产套现收单/黄牛代操（「万30收」「85出208」）、好友助力、陌生积分清零钓鱼短信，以及非目标机构促销（酒店/票务/铁路/外卖/电商商城/运营商/POS收单）。"
        }

        var text = """
        你是个人权益与优惠雷达的第一阶段【宽松初筛器】，目标机构范围：【\(enabled)】及其官方合作权益服务商（如龙腾出行/空港易行代发银行贵宾厅礼遇）。\(channelContextLead)
        （PolicyCompiler 编译策略边界 · \(channelProfile.rawValue)）
        \(PolicyCompiler.compileTriageClauses(for: channelProfile))
        \(extraExclusion)
        原则：初筛宁宽勿严，拿不准或疑似目标机构相关权益一律判 true 交给下一阶段细审。
        """
        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\n用户偏好：\(settings.userPreferencePrompt)"
        }
        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")
        if !excluded.isEmpty {
            text += "\n排除关键字：\(excluded)"
        }
        return text
    }

    /// Builds a 100% message-independent static system prompt per `ChannelProfile` so Cloud API prompt caching
    /// (Anthropic `cache_control: ephemeral`, OpenAI/oMLX automatic prefix cache) stays 100% warm per channel
    /// while trimming irrelevant cross-channel noise instructions (e.g. zero group-chatter/OCR rules for SMS).
    public static func buildStaticSystemInstructions(
        settings: AppSettings,
        channelProfile: ChannelProfile = .manual
    ) -> String {
        let enabledLabels = OfferPolicySpec.enabledDomainLabels(for: settings, compact: false)
        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")

        let channelAttributionNote: String = switch channelProfile {
        case .sms:
            "【渠道特征：官方/网关短信】可信任官方短号与【】署名，聚焦真实福利、活动时间与达标条件。"
        case .wechatSubscription:
            "【渠道特征：官方订阅号/公众号推送】发件人官方号名可直接作为可信出资机构先验，无需担心群名冒充；重点区分真实可参与优惠与办卡/理财/品牌软文。"
        case .wechatGroup:
            "【渠道特征：微信群聊】发件人仅为群名称（绝不能当作机构名），支持群友口语转述与转发卡片；必须从正文、链接域名或图片中识别真实出资银行/航司/支付平台。"
        case .manual:
            "【渠道特征：手动/分享录入】可能来自短信、微信群、订阅号或网页海报截图，结合正文与图片全面判断。"
        }

        var lines: [String] = [
            "你是一个运行在 Mac 上的个人权益与优惠筛选助手。请完整阅读整条消息，基于第一性原理自主思考判断：这是谁提供的权益、用户能否通过行动获得真实价值、以及它属于活动还是奖励。",
            channelAttributionNote,
            OfferPolicySpec.timeConversionClause,
            OfferPolicySpec.attributionClause,
            "【统一策略边界（PolicyCompiler 编译 · \(channelProfile.rawValue)）】\n\(PolicyCompiler.compileExtractionClauses(tier: .full, for: channelProfile))",
            "【第一性原理价值判断（勿局限于枚举词表）】关注机构范围：\(enabledLabels)（含港卡/虚拟银行如汇立银行 WeLab Bank、恒生银行、中银香港等），以及由上述机构出资、经第三方权益服务商代发给持卡人/会员的专属权益（例如龙腾出行代发的银行信用卡机场贵宾厅券码）。只要消息满足两条本质标准：① 属于上述机构或其合作方给予用户的真实好处或防过期权益提醒（含现金/立减/返现/券码/多倍积分/个人养老金缴存立减金/航司里程即将到期兑换提醒/机场贵宾厅/快速安检/体检洁牙/接送机/观演门票/实物或红包兑换/任何新型礼遇）；② 用户需要主动报名、刷卡达标、点击领取、凭码兑换、预约使用或及时兑换以防过期浪费，一律判定 messageType = actionable_deal 且 isDeal = true。",
            "【净增量价值原则（分期、透支、贷款与积分消费）】判断任何金融/积分活动，核心看用户是否获得额外的净新增收益：① 分期/贷款/透支类：如果只是利息或手续费打折（如“账单分期3折/5折”“现金分期利率5折”“透支转账手续费5折”“查分期资格”“乐分易预授信”）或“借钱首期免息”诱导借贷，用户依然要付息或背债，一律判 card_or_limit_ad 且 isDeal = false；仅真正商城 0 息免息分期或免息叠加满减/净赚返现才判 true。② 积分/里程消费类：银行诱导消耗自有积分按常规比例抵扣消费（如“积分抵现金”“积分抵现/积分抵扣最高10%/20元”“1000积分抵1元”“积分当钱花”）或商城常规高积分换大米/牙膏/保温杯等普通日用品，银行未额外补贴、用户无净增量收益，一律判 other_noise 且 isDeal = false；但如果属于兑换高价值核心权益（年费减免、酒店房晚、贵宾厅、接送机、体检洁牙、机票）、附带额外加赠/加送（如积分兑里程加赠50%、积分抵现再送红包/立减金）、额外多赚积分（双倍/10倍积分、达标赠里程）、极低象征积分撬动高补贴（如6积分兑乘车券享10笔返现）或明确即将过期清零提醒，必须保留判 true。",
            channelProfile.enablesOTPAndPhishingRules
                ? "【非目标品牌与渠道排除】缺少具体银行/航司官方署名的陌生积分清零/换购通知，以及非上述四类机构的酒店/票务/铁路/普通商品/运营商/快递广告（如希尔顿荣誉客会、淘票票、12306、中国电信、美团外卖、抖音商城、京东买药等，除非由目标四类机构直接发起）一律判 other_noise。中奖或达标后需要用户主动登录 App/点击链接领取或限时兑换的奖励，不属于自动入账，必须收录！"
                : "【非目标品牌与渠道排除】非上述四类机构的酒店/票务/铁路/普通商品/运营商/快递广告（如希尔顿荣誉客会、淘票票、12306、中国电信、美团外卖、抖音商城、京东买药等，除非由目标四类机构直接发起）一律判 other_noise。中奖或达标后需要用户主动登录 App/点击链接领取或限时兑换的奖励，不属于自动入账，必须收录！",
            OfferPolicySpec.offerKindClause,
            OfferPolicySpec.campaignTargetAndRecurrenceClause
        ]

        if channelProfile.enablesGroupChatterAndSpamRules {
            lines.append("【群聊与截图 OCR 净化规则】群友晒的支付成功/消费账单/信用卡还款/转账凭证/卡面照片/“刷卡金已到账”“立减金已领取”炫耀晒单一律判定 isDeal=false（messageType=other_noise）；办理新卡新客礼（如“新户启卡礼”）和需办理大额分期放款的活动一律判定 isDeal=false；严禁把手机状态栏时间、信号电量或界面编号误抽为优惠码或口令；若图片 OCR 存在明显形近错别字（如「市减券」「消贵」「还效」「详竹」），输出标题和利益摘要时自动纠偏为正常中文；若微信支付发来“你有多张优惠券即将过期”且其中包含任意一张目标银行/支付平台立减金，即使列表第一张是零食外卖券也必须判定 isDeal=true 并提取其中目标券。")
        } else if channelProfile.enablesOCRCleanupPrompt {
            lines.append("【海报 OCR 净化规则】严禁把手机状态栏时间、信号电量或界面编号误抽为优惠码或口令；若图片 OCR 存在明显形近错别字，输出标题和利益摘要时自动纠偏为正常中文。")
        }
        lines.append(OfferPolicySpec.actionEntryClause)

        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("用户补充偏好：\(settings.userPreferencePrompt)")
        }
        if !excluded.isEmpty {
            lines.append("用户明确不看的关键字：\(excluded)。")
        }
        lines.append("全程使用简体中文输出。")
        return lines.joined(separator: "\n")
    }

    public static func buildInstructions(
        settings: AppSettings,
        anchorDate: Date,
        userHint: String?,
        feedbackExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .manual
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        var lines: [String] = [
            buildStaticSystemInstructions(settings: settings, channelProfile: channelProfile),
            "基准时间：\(formatter.string(from: anchorDate))。"
        ]
        if !feedbackExamples.isEmpty {
            let formatted = feedbackExamples.prefix(2).map { $0.formattedLine() }.joined(separator: "\n")
            lines.append("用户历史相似纠错参考（优先尊重用户口径）：\n\(formatted)")
        }
        if let hint = userHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("本次重新分析的用户特别提示：\(hint)")
        }
        return lines.joined(separator: "\n")
    }

    /// Builds a dynamic, XML-fenced user prompt body for Cloud APIs so volatile per-message fields
    /// (`anchorDate`, `feedbackExamples`, `userHint`) never invalidate the cached System Prompt prefix
    /// and untrusted feedback snippets stay isolated inside User role.
    public static func buildCloudUserPromptBody(
        input: DealAnalysisInput,
        ocrText: String,
        maxOCRChars: Int = 6000,
        facts: GroundedMessageFacts? = nil
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        var sections: [String] = [
            "<context anchor_date=\"\(formatter.string(from: input.receivedAt))\" channel=\"\(input.channelProfile.rawValue)\" />"
        ]
        if !input.feedbackExamples.isEmpty {
            let formatted = input.feedbackExamples.prefix(2).map { $0.formattedLine() }.joined(separator: "\n")
            sections.append("<calibration_examples>\n\(formatted)\n</calibration_examples>")
        }
        if let hint = input.userHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            sections.append("<user_hint>\n\(hint)\n</user_hint>")
        }
        sections.append("<message>\n\(buildPromptBody(input: input, ocrText: ocrText, maxOCRChars: maxOCRChars, facts: facts))\n</message>")
        return sections.joined(separator: "\n\n")
    }

    /// Streamlined, guardrail-safe Stage-2A intent classification prompt for on-device Apple FoundationModels.
    /// Compiled per `ChannelProfile` from `PolicyCompiler.registry` so Edge and Cloud rules never drift.
    public static func buildIntentClassificationInstructions(
        settings: AppSettings,
        userHint: String?,
        feedbackExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .manual
    ) -> String {
        let enabledLabels = OfferPolicySpec.enabledDomainLabels(for: settings, compact: true)

        var lines: [String] = [
            "你是消息意图分类器（PolicyCompiler 编译 · \(channelProfile.displayName)）。先判断真实出资机构与是否需要用户行动，再严格从 7 个 intent 枚举中择一归类："
        ]
        lines.append(contentsOf: PolicyCompiler.compileIntentClassificationClauses(
            enabledLabels: enabledLabels,
            channelProfile: channelProfile
        ))
        lines.append(OfferPolicySpec.attributionClause)
        lines.append(OfferPolicySpec.offerKindClause)

        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("用户偏好：\(settings.userPreferencePrompt)")
        }
        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")
        if !excluded.isEmpty {
            lines.append("排除关键字：\(excluded)")
        }
        if !feedbackExamples.isEmpty {
            let formatted = feedbackExamples.prefix(2).map { $0.formattedLine() }.joined(separator: "\n")
            lines.append("用户历史纠错参考：\n\(formatted)")
        }
        if let hint = userHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("用户特别提示：\(hint)")
        }
        return lines.joined(separator: "\n")
    }

    /// Truncates long OCR transcripts while preserving both the head (titles/issuer) and tail (deadlines/signatures),
    /// preventing long promotional posters from overflowing the 8,192-token on-device context window.
    public static func truncateOCRText(_ ocrText: String, maxChars: Int) -> String {
        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxChars > 0, trimmed.count > maxChars else { return trimmed }
        let marker = "\n…[中间内容已省略]…\n"
        let budget = max(0, maxChars - marker.count)
        let headCount = Int(Double(budget) * 0.65)
        let tailCount = max(0, budget - headCount)
        let head = trimmed.prefix(headCount)
        let tail = tailCount > 0 ? trimmed.suffix(tailCount) : ""
        return "\(head)\(marker)\(tail)"
    }

    public static func buildPromptBody(
        input: DealAnalysisInput,
        ocrText: String,
        maxOCRChars: Int = 6000,
        facts: GroundedMessageFacts? = nil
    ) -> String {
        var sections: [String] = []
        if !input.sender.isEmpty {
            sections.append("来源/发件人：\(input.sender)")
        }
        let resolvedFacts = facts ?? GroundedMessageFacts.extract(input: input, ocrText: ocrText)
        let promptHints = resolvedFacts.formattedForPrompt()
        if !promptHints.isEmpty {
            sections.append("确定性前置解析线索（供核对机构与精确链接，勿编造）：\n\(promptHints)")
        }
        if !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("原始文本：\n\(input.text)")
        }
        let boundedOCR = Self.truncateOCRText(ocrText, maxChars: maxOCRChars)
        if !boundedOCR.isEmpty {
            sections.append("图片本地 OCR 识别文字（用于精确核对优惠码、链接和小字细节）：\n\(boundedOCR)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// Formats messages into XML-fenced `<msg>` blocks so internal newlines or numeric prefixes inside an SMS
    /// can never corrupt batch index alignment or inject prompt instructions.
    public static func formatFencedBatchMessages(_ items: [(sender: String, text: String)]) -> String {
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

    /// Formats rescued False-Negative examples into a compact `<recall_corrections>` User Prompt tail block
    /// for Stage-1 Triage without modifying the static System Prompt (preserves KV prefix caches).
    public static func formatTriageRecallCorrectionsBlock(_ examples: [UserFeedbackExample]) -> String {
        let rescues = examples.filter { $0.isDeal }.prefix(3)
        guard !rescues.isEmpty else { return "" }
        let lines = rescues.map { $0.formattedLine() }.joined(separator: "\n")
        return """
        <recall_corrections>
        用户近期纠正过以下曾被漏筛的真实优惠，若本批消息出现相似句式或同类机构优惠请务必保留（isDeal=true）：
        \(lines)
        </recall_corrections>
        """
    }
}
