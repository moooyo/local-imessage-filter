import Foundation

/// Controls default time-of-day when parsing date-only strings (`YYYY-MM-DD`).
public enum DateParseRole: Sendable {
    case start
    case expire
}

extension AIAnalyzerService {
    // MARK: - Prompting

    func buildTriageInstructions(settings: AppSettings) -> String {
        let enabled = settings.enabledDomains.map { domain -> String in
            switch domain {
            case .bank: "各大商业银行（信用卡与借记卡）"
            case .cardNetwork: "国际与国内卡组织（美国运通/Visa/万事达/JCB/中国银联）"
            case .payment: "各类支付平台与支付渠道（微信支付/支付宝/抖音支付/云闪付/京东支付/美团支付/Apple Pay/华为支付/数字人民币等）"
            case .airline: "各大航空公司"
            }
        }.joined(separator: "、")

        var text = """
        你是个人权益与优惠雷达的第一阶段【宽松初筛器】，请基于用户本质价值做第一性原理判断，不要局限于固定词汇表。
        【判 true（保留）】只要消息通知或分享了【\(enabled)】或其官方合作权益服务商（如龙腾出行/空港易行代发银行贵宾厅礼遇）提供的真实福利、礼遇、回馈、省钱机会——包括微信群友口语简写（如「浦发抖音还款3000-20」「华夏xyk领2次」「中行汽车卡领30加油券」「工行满100减20」）、提额送积分/立减金、个人养老金缴存立减金、活动达标或奖励已解锁需登录 App 领取/凭码兑换的通知（如航司积分/里程/立减金待领取）、高价值积分兑换核心权益（如信用卡年费减免/贵宾厅/酒店房晚/机票），或航司里程/银行积分/优惠券即将到期提醒——一律判 true。
        【仅明确排除（判 false）】
        1. 纯回执、自动入账与晒单：纯「已报名成功 / 已成功登记 / 无需再次登记」回执；返现已触发并将「自动入账 / 已自动打入余额（无需任何操作或手动领取）」的通知；微信群友炫耀「刷卡金已到账 / 立减金已领取成功」等个人晒单或支付/还款截图。
        2. 办卡、提额与借贷推销：一切办新卡或升级卡推销（哪怕附赠办卡礼）、不带赠礼的纯临时/固定提额通知、仅利息/手续费打折或借贷/乐分易/首期免息分期推销、保险/理财推销。
        3. 无增量积分与非目标噪音：仅消耗自有积分的常规「积分抵现金 / 1000积分抵1元」或高积分兑换普通日用品（大米/保温杯等）；纯闲聊提问（如「我也不显示」「真羡慕」「怎么领不了」）、灰产套现收单/黄牛代操（如「万30收」「85出208」「私发链接代操作」）、好友助力/砍一刀/找搭子、验证码、登录/动账/转账/余额/普通还款/账单提醒、无具体银行/航司署名的陌生积分清零钓鱼短信，以及与上述四类机构无关的酒店/票务/铁路/电商零售/外卖/快递/打车/政务/运营商广告。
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

    /// Builds a 100% message-independent static system prompt so Cloud API prompt caching
    /// (Anthropic `cache_control: ephemeral`, OpenAI automatic prefix cache) stays warm across batch scans.
    /// Volatile per-message data (`anchorDate`, `feedbackExamples`, `userHint`) belongs in the User prompt.
    func buildStaticSystemInstructions(settings: AppSettings) -> String {
        let enabledLabels = OfferPolicySpec.enabledDomainLabels(for: settings, compact: false)
        let excluded = settings.excludedKeywords.filter { !$0.isEmpty }.joined(separator: "、")

        var lines: [String] = [
            "你是一个运行在 Mac 上的个人权益与优惠筛选助手。请完整阅读整条消息（及图片），基于第一性原理自主思考判断：这是谁提供的权益、用户能否通过行动获得真实价值、以及它属于活动还是奖励。",
            OfferPolicySpec.timeConversionClause,
            OfferPolicySpec.attributionClause,
            "【第一性原理价值判断（勿局限于枚举词表）】关注机构范围：\(enabledLabels)（含港卡/虚拟银行如汇立银行 WeLab Bank、恒生银行、中银香港等），以及由上述机构出资、经第三方权益服务商代发给持卡人/会员的专属权益（例如龙腾出行代发的银行信用卡机场贵宾厅券码）。只要消息满足两条本质标准：① 属于上述机构或其合作方给予用户的真实好处或防过期权益提醒（含现金/立减/返现/券码/多倍积分/个人养老金缴存立减金/航司里程即将到期兑换提醒/机场贵宾厅/快速安检/体检洁牙/接送机/观演门票/实物或红包兑换/任何新型礼遇）；② 用户需要主动报名、刷卡达标、点击领取、凭码兑换、预约使用或及时兑换以防过期浪费——即便来自微信群友口语转述或转发卡片且不带官方【】署名，只要明确提到具体目标银行/航司/支付平台和可参与福利，也一律判定 messageType = actionable_deal 且 isDeal = true。",
            "【净增量价值原则（分期、透支、贷款与积分消费）】判断任何金融/积分活动，核心看用户是否获得额外的净新增收益：① 分期/贷款/透支类：如果只是利息或手续费打折（如“账单分期3折/5折”“现金分期利率5折”“透支转账手续费5折”“查分期资格”“乐分易预授信”）或“借钱首期免息”诱导借贷，用户依然要付息或背债，一律判 card_or_limit_ad 且 isDeal = false；仅真正商城 0 息免息分期或免息叠加满减/净赚返现才判 true。② 积分/里程消费类：银行诱导消耗自有积分按常规比例抵扣消费（如“积分抵现金”“积分抵现/积分抵扣最高10%/20元”“1000积分抵1元”“积分当钱花”）或商城常规高积分换大米/牙膏/保温杯等普通日用品，银行未额外补贴、用户无净增量收益，一律判 other_noise 且 isDeal = false；但如果属于兑换高价值核心权益（年费减免、酒店房晚、贵宾厅、接送机、体检洁牙、机票）、附带额外加赠/加送（如积分兑里程加赠50%、积分抵现再送红包/立减金）、额外多赚积分（双倍/10倍积分、达标赠里程）、极低象征积分撬动高补贴（如6积分兑乘车券享10笔返现）或明确即将过期清零提醒，必须保留判 true。",
            "【仅排除以下非目标内容】验证码、取件码、普通账单/消费/转账/还款/开通约定还款提醒、临时或固定额度提升通知/邀请、一切推销办新卡或升级白金卡（哪怕附赠“办卡领50元立减金/免年费”也一律排除）、仅利息/手续费打折仍需付费的分期/透支转账/借贷推销、保险推销（如苏惠保/车险）、纯理财/基金广告、纯“已成功报名”回执、已经自动入账且无需用户再领取/兑换/防过期的返现通知、缺少具体银行/航司官方署名的陌生积分清零/换购通知，以及非上述四类机构的酒店/票务/铁路/普通商品/运营商/快递广告（如希尔顿荣誉客会、淘票票、12306、中国电信、美团外卖、抖音商城、京东买药等，除非由目标四类机构直接发起）。中奖或达标后需要用户主动登录 App/点击链接领取或限时兑换的奖励，不属于自动入账，必须收录！",
            OfferPolicySpec.offerKindClause,
            OfferPolicySpec.campaignTargetAndRecurrenceClause,
            "【群聊与截图 OCR 净化规则】群友晒的支付成功/消费账单/信用卡还款/转账凭证/卡面照片/“刷卡金已到账”“立减金已领取”炫耀晒单一律判定 isDeal=false（messageType=other_noise）；办理新卡新客礼（如“新户启卡礼”）和需办理大额分期放款的活动一律判定 isDeal=false；严禁把手机状态栏时间、信号电量或界面编号误抽为优惠码或口令；若图片 OCR 存在明显形近错别字（如「市减券」「消贵」「还效」「详竹」），输出标题和利益摘要时自动纠偏为正常中文；若微信支付发来“你有多张优惠券即将过期”且其中包含任意一张目标银行/支付平台立减金，即使列表第一张是零食外卖券也必须判定 isDeal=true 并提取其中目标券。",
            OfferPolicySpec.actionEntryClause
        ]

        if !settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("用户补充偏好：\(settings.userPreferencePrompt)")
        }
        if !excluded.isEmpty {
            lines.append("用户明确不看的关键字：\(excluded)。")
        }
        lines.append("全程使用简体中文输出。")
        return lines.joined(separator: "\n")
    }

    func buildInstructions(
        settings: AppSettings,
        anchorDate: Date,
        userHint: String?,
        feedbackExamples: [UserFeedbackExample] = []
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        var lines: [String] = [
            buildStaticSystemInstructions(settings: settings),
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
    func buildCloudUserPromptBody(
        input: DealAnalysisInput,
        ocrText: String,
        maxOCRChars: Int = 6000,
        facts: GroundedMessageFacts? = nil
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd (EEEE) HH:mm"

        var sections: [String] = [
            "<context anchor_date=\"\(formatter.string(from: input.receivedAt))\" />"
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
    /// Shares canonical attribution & offer-kind clauses from `OfferPolicySpec` so Edge and Cloud rules never drift.
    func buildIntentClassificationInstructions(
        settings: AppSettings,
        userHint: String?,
        feedbackExamples: [UserFeedbackExample] = []
    ) -> String {
        let enabledLabels = OfferPolicySpec.enabledDomainLabels(for: settings, compact: true)

        var lines: [String] = [
            "你是消息意图分类器。先判断真实出资机构与是否需要用户行动，再严格从 7 个 intent 枚举中择一归类：",
            "1. actionableDeal：真实出资机构属于【\(enabledLabels)】（含港卡/虚拟银行，及龙腾出行/空港易行等为某银行持卡人代发的贵宾厅权益，或虽无【】括号但正文明示银行App如掌上生活/工银e生活并给出券码/链接），满足以下任一且需用户行动：① 净新增优惠/返现/满减/立减券/代金券/口令红包/0息免息叠加立减/个人养老金缴存立减金/积分加赠/持卡人免费礼遇（贵宾厅、快速安检、接送机、体检洁牙）；② 活动达标或奖励已解锁但需用户登录 App 领取或凭码兑换的通知（绝不是 autoCreditedNotice！）；③ 官方银行或航司的券或里程即将失效/到期提醒。",
            "2. cardLimitOrPaidInstallment：一切邀请办理新信用卡或升级白金卡（哪怕附赠“首刷送立减金/免年费/拉杆箱”也一律归此类！）、固定或临时额度提升邀请、借贷预授信、或仅手续费/利率打折（仍需付费付息）的分期推广。",
            "3. enrollmentReceipt：仅确认“已成功报名/已登记成功/无需重复报名”的回执。",
            "4. autoCreditedNotice：返现已触发并将自动入账或已自动打入余额，明确无需领取或操作（注意：需要凭码兑换或点击领取的达标通知属于 actionableDeal）。",
            "5. insuranceOrWealth：各类保险参保/投保/续保（如惠民保/苏惠保/车险/意外险）、银行理财产品、基金申购推广。",
            "6. nonTargetBrandPromo：非四类目标机构的商品或服务促销，如电信运营商（中国电信/移动/联通）、POS收单机构（星驿付/中付/银盛/拉卡拉）、外卖餐饮（美团外卖）、零售药房与电商商城（京东买药/抖音商城）、酒店（希尔顿）、票务（淘票票）、铁路（12306）。只有明确写美团支付/京东支付/抖音支付才属支付平台。",
            "7. routinePointsOrAccountNoise：验证码、消费动账、账单/还款提醒、取件码、微信群里的闲聊/提问/晒单截图（交易详情、支付成功、信用卡还款、转账凭证但未介绍公共优惠活动）、无具体银行或航司官方署名的陌生积分兑换通知、或仅消耗用户自有积分按常规比例抵现/在积分商城用数万积分兑换实物商品（无额外加赠补贴）。",
            OfferPolicySpec.attributionClause,
            OfferPolicySpec.offerKindClause
        ]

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

    func buildPromptBody(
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

    // MARK: - Post-Validation & Hallucination Guardrails

    func finalizeResult(
        isDeal: Bool,
        offerKindRaw: String,
        recurrenceRaw: String,
        recurrenceNote: String,
        progressUnitRaw: String,
        targetValue: Double,
        tiersSummary: [String],
        rewardDescription: String,
        payoutTiming: String,
        isCompletionNotice: Bool,
        completedCampaignHint: String,
        confidence: Double,
        reason: String,
        domainRaw: String,
        issuerRaw: String,
        title: String,
        benefitSummary: String,
        conditions: [String],
        startTimeRaw: String,
        expireTimeRaw: String,
        rawTimeText: String,
        codes: [String],
        links: [String],
        participationGuide: String,
        detectedQRCodes: [DetectedQRCode],
        input: DealAnalysisInput,
        ocrText: String,
        settings: AppSettings,
        providerName: String,
        precomputedFacts: GroundedMessageFacts? = nil,
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        if let recorder = Self.currentRecorder {
            recorder.record(RawExtractionSnapshot(
                isDeal: isDeal,
                offerKindRaw: offerKindRaw,
                recurrenceRaw: recurrenceRaw,
                recurrenceNote: recurrenceNote,
                progressUnitRaw: progressUnitRaw,
                targetValue: targetValue,
                tiersSummary: tiersSummary,
                rewardDescription: rewardDescription,
                payoutTiming: payoutTiming,
                isCompletionNotice: isCompletionNotice,
                completedCampaignHint: completedCampaignHint,
                confidence: confidence,
                reason: reason,
                domainRaw: domainRaw,
                issuerRaw: issuerRaw,
                title: title,
                benefitSummary: benefitSummary,
                conditions: conditions,
                startTimeRaw: startTimeRaw,
                expireTimeRaw: expireTimeRaw,
                rawTimeText: rawTimeText,
                codes: codes,
                links: links,
                participationGuide: participationGuide,
                detectedQRCodes: detectedQRCodes,
                sender: input.sender,
                text: input.text,
                imageFilePaths: input.imageURLs.map(\.path),
                receivedAt: input.receivedAt,
                sourceKind: input.sourceKind,
                sourceMessageID: input.sourceMessageID,
                userHint: input.userHint,
                ocrText: ocrText,
                providerName: providerName
            ))
        }

        // Reuse the single pre-extracted `GroundedMessageFacts` snapshot and run the 5-stage auditable pipeline.
        let facts = precomputedFacts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        var context = OfferValidationContext(
            isDeal: isDeal,
            offerKindRaw: offerKindRaw,
            recurrenceRaw: recurrenceRaw,
            recurrenceNote: recurrenceNote,
            progressUnitRaw: progressUnitRaw,
            targetValue: targetValue,
            tiersSummary: tiersSummary,
            rewardDescription: rewardDescription,
            payoutTiming: payoutTiming,
            isCompletionNotice: isCompletionNotice,
            completedCampaignHint: completedCampaignHint,
            confidence: confidence,
            reason: reason,
            domainRaw: domainRaw,
            issuerRaw: issuerRaw,
            title: title,
            benefitSummary: benefitSummary,
            conditions: conditions,
            startTimeRaw: startTimeRaw,
            expireTimeRaw: expireTimeRaw,
            rawTimeText: rawTimeText,
            codes: codes,
            links: links,
            participationGuide: participationGuide,
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: providerName,
            facts: facts,
            policy: policy
        )
        return OfferValidationPipeline.run(&context)
    }
}
