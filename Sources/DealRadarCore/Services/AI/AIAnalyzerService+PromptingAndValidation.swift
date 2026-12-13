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

        // Normalize known institution aliases & regional branches via open-world IssuerRegistry
        // while preserving unseen real institutions untouched.
        let modelDomain = DealDomain.fromModelOutput(domainRaw) ?? .bank
        let cleanedIssuer = issuerRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = IssuerRegistry.resolve(rawIssuer: cleanedIssuer, modelDomain: modelDomain)
        var resolvedDomain = resolved.domain
        var normalizedIssuer = resolved.issuerName

        // Reuse the single pre-extracted `GroundedMessageFacts` snapshot instead of re-running scattered regex passes.
        let facts = precomputedFacts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let sourceWithSender = facts.sourceWithSender
        let groundingHints = facts.issuerHints
        if policy.isEnabled(.issuerCanonicalOverride) {
            if let grounded = Self.groundedCanonicalIssuer(
                hints: groundingHints,
                sourceWithSender: sourceWithSender,
                currentIssuer: normalizedIssuer,
                currentDomain: resolvedDomain
            ) {
                normalizedIssuer = grounded.issuerName
                resolvedDomain = grounded.domain
            }

            // Correct small-model card-network misattribution (e.g., English "Visa" SMS emitted as "美国运通").
            if resolvedDomain == .cardNetwork,
               let groundedNetwork = Self.groundedCardNetworkIssuer(in: sourceWithSender, currentIssuer: normalizedIssuer) {
                normalizedIssuer = groundedNetwork
            }
        }

        var effectiveIsDeal = isDeal
        var effectiveReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)

        // Recover real known issuer from message text when a small model emits a generic placeholder ("银行"),
        // a bare URL host ("cup.com"), a transit-card target ("八达通"/"西瓜卡"), a WeChat group name ("通天马牌"),
        // or an ungrounded bank name ("中国工商银行" for "中行汽车卡"),
        // provided the model's confidence is non-trivial (>= 0.35) so hard negatives stay rejected.
        let looksLikeBareHostOrAbbrev = (normalizedIssuer.contains(".") || normalizedIssuer.lowercased() == "cup")
            && !normalizedIssuer.contains("银行") && !normalizedIssuer.contains("航空")
        let isWeChatGroupNameIssuer: Bool = {
            guard input.sourceKind == .wechat,
                  let msgID = input.sourceMessageID, msgID.contains("@chatroom") else {
                return false
            }
            let senderTrim = input.sender.trimmingCharacters(in: .whitespacesAndNewlines)
            let issuerTrim = normalizedIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard issuerTrim.count >= 2, !senderTrim.isEmpty else { return false }
            // Known banks/airlines/payments/networks are never blocked even if a group shares their name.
            if IssuerRegistry.matchKnownIssuer(rawIssuer: issuerTrim) != nil { return false }
            return senderTrim.localizedCaseInsensitiveContains(issuerTrim)
                || issuerTrim.localizedCaseInsensitiveContains(senderTrim)
        }()
        let isTransitTargetIssuer = IssuerRegistry.isTransitCardChannel(normalizedIssuer)
        let needsIssuerRecovery = Self.isGenericOrSuspiciousIssuer(normalizedIssuer)
            || looksLikeBareHostOrAbbrev
            || isWeChatGroupNameIssuer
            || isTransitTargetIssuer
            || Self.isUngroundedIssuerHallucination(
                issuer: normalizedIssuer,
                hints: groundingHints,
                sourceWithSender: sourceWithSender
            )
        if policy.isEnabled(.issuerCanonicalOverride) && effectiveIsDeal && needsIssuerRecovery && confidence >= 0.35,
           let recovered = IssuerRegistry.findFirstKnownIssuer(in: "\(input.text)\n\(ocrText)")
                ?? IssuerRegistry.matchOfficialURLHost(in: sourceWithSender) {
            normalizedIssuer = recovered.canonicalName
            resolvedDomain = recovered.domain
        }

        // Fix payment-channel misattribution so bank-funded offers paid via Alipay / WeChat Pay / Cloud QuickPass
        // / Apple Pay (or credited as WeChat/Alipay vouchers) always belong to the funding bank, and AlipayHK
        // never gets filed under mainland Alipay.
        if policy.isEnabled(.paymentToBankPromotion) && effectiveIsDeal && resolvedDomain == .payment {
            let metaCombined = "\(title)\n\(benefitSummary)\n\(input.text)"
            if normalizedIssuer == "支付宝",
               metaCombined.range(of: #"(?i)alipay\s*hk|alipay\+|港版支付宝|支付宝香港"#, options: .regularExpression) != nil {
                normalizedIssuer = "AlipayHK"
                resolvedDomain = .payment
            }

            let bankExclusiveCues = "\(title)\n\(benefitSummary)\n\(ocrText)".range(
                of: #"(刷卡金|信用卡|借记卡|储蓄卡|资产提升|升金有礼|日均资产|金融资产|掌银|买单吧|缤纷生活|e生活)"#,
                options: .regularExpression
            ) != nil
            let promotedBankOrNetwork: CanonicalIssuer? = {
                if let inTitle = IssuerRegistry.findFirstKnownIssuer(in: title),
                   inTitle.domain == .bank || inTitle.domain == .cardNetwork {
                    return inTitle
                }
                if let inBenefit = IssuerRegistry.findFirstKnownIssuer(in: benefitSummary),
                   inBenefit.domain == .bank || inBenefit.domain == .cardNetwork {
                    return inBenefit
                }
                if let byURL = IssuerRegistry.matchOfficialURLHost(in: sourceWithSender),
                   byURL.domain == .bank || byURL.domain == .cardNetwork {
                    return byURL
                }
                if bankExclusiveCues,
                   let inBody = IssuerRegistry.findFirstKnownIssuer(in: "\(input.text)\n\(ocrText)"),
                   inBody.domain == .bank || inBody.domain == .cardNetwork {
                    return inBody
                }
                return nil
            }()
            if let promoted = promotedBankOrNetwork {
                normalizedIssuer = promoted.canonicalName
                resolvedDomain = promoted.domain
            } else if bankExclusiveCues {
                // Clearly a bank credit-card / AUM promo (e.g. unbranded ranking screenshot mentioning
                // "支付宝微信消费可抵扣" or "领600元微信立减金") with no identifiable bank -> never misfile under payment!
                let isStrictlyBankProduct = "\(title)\n\(benefitSummary)\n\(ocrText)".range(
                    of: #"(刷卡金|资产提升|升金有礼|日均资产|信用卡消费排名|消费排名竞赛)"#,
                    options: .regularExpression
                ) != nil
                if isStrictlyBankProduct {
                    effectiveIsDeal = false
                    effectiveReason = "银行信用卡/资产提升活动缺少具体出资银行署名，不归类到支付渠道"
                }
            }
        }

        // Single-bank co-branded card attribution: when a model files a bank-specific card offer (e.g. "平安车主卡，万事达好一点 / 每月300-60加油券")
        // under the card network (`万事达`/`Visa`/`中国银联`), promote it to the issuing bank unless the sender is a card-network shortcode
        // or the text explicitly describes a multi-bank / network-wide campaign.
        if policy.isEnabled(.coBrandCardNetworkToBank)
            && effectiveIsDeal
            && resolvedDomain == .cardNetwork
            && groundingHints.senderIssuer?.domain != .cardNetwork {
            let fullBody = "\(title)\n\(benefitSummary)\n\(input.text)\n\(ocrText)"
            let isNetworkWideOffer = fullBody.range(
                of: #"(?:所有|任意|各大银行|各银行|各行|境内发行|全网|发行的\s*(?:银联|Visa|万事达|运通|JCB))"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            if !isNetworkWideOffer {
                let bankCardPattern = #"(?:平安|招行|招商|工行|工商|建行|建设|农行|农业|中行|中国银行|交行|交通|广发|兴业|中信|浦发|光大|民生|华夏|邮储|汇丰|渣打|花旗|恒生|东亚|宁波|北京|上海|南京|杭州|江苏)(?:银行)?[^\n，,。；;]{0,6}(?:车主卡|信用卡|白金卡|金卡|普卡|钻卡|世界卡|黑金卡|联名卡|借记卡|储蓄卡|卡)"#
                let promotedBank: CanonicalIssuer? = {
                    if let inTitle = IssuerRegistry.findFirstKnownIssuer(in: title), inTitle.domain == .bank {
                        return inTitle
                    }
                    if let inBenefit = IssuerRegistry.findFirstKnownIssuer(in: benefitSummary), inBenefit.domain == .bank {
                        return inBenefit
                    }
                    if let range = "\(input.text)\n\(ocrText)".range(of: bankCardPattern, options: .regularExpression),
                       let matched = IssuerRegistry.findFirstKnownIssuer(in: String("\(input.text)\n\(ocrText)"[range])),
                       matched.domain == .bank {
                        return matched
                    }
                    return nil
                }()
                if let promotedBank {
                    normalizedIssuer = promotedBank.canonicalName
                    resolvedDomain = .bank
                }
            }
        }

        // Reject anonymous/generic/group-name/transit-card/telecom-carrier issuers AFTER deterministic recovery.
        let stillIsWeChatGroupName: Bool = {
            guard isWeChatGroupNameIssuer,
                  IssuerRegistry.matchKnownIssuer(rawIssuer: normalizedIssuer) == nil else {
                return false
            }
            let senderTrim = input.sender.trimmingCharacters(in: .whitespacesAndNewlines)
            let issuerTrim = normalizedIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
            return !issuerTrim.isEmpty && (senderTrim.localizedCaseInsensitiveContains(issuerTrim) || issuerTrim.localizedCaseInsensitiveContains(senderTrim))
        }()
        if effectiveIsDeal && (Self.isGenericOrSuspiciousIssuer(normalizedIssuer) || stillIsWeChatGroupName || IssuerRegistry.isTransitCardChannel(normalizedIssuer)) {
            effectiveIsDeal = false
            effectiveReason = "缺少明确的目标出资机构署名（已拦截群名/交通卡/匿名占位符）"
        }
        if effectiveIsDeal && IssuerRegistry.isTelecomCarrier(normalizedIssuer) {
            effectiveIsDeal = false
            effectiveReason = "运营商流量/漫游推广不属于银行、卡组织、支付平台或航司优惠"
        }

        // Reject personal "already credited / already claimed" bragging posts (not pending rewards, completion codes, or expiry alerts).
        let cleanTitleForGuard = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasModelRedemptionCodes = codes.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if policy.isEnabled(.personalCreditedBragReject)
            && effectiveIsDeal
            && !isCompletionNotice
            && !hasModelRedemptionCodes
            && (cleanTitleForGuard.contains("已到账") || cleanTitleForGuard.contains("已领取"))
            && !cleanTitleForGuard.contains("待领") && !cleanTitleForGuard.contains("即将过期")
            && !cleanTitleForGuard.contains("到期") && !cleanTitleForGuard.contains("提醒") {
            effectiveIsDeal = false
            effectiveReason = "个人返现已到账/已领取记录，非待参与或待领取优惠"
        }

        // Reject hallucinated institution attributions on pure-text messages (no poster logos) when neither
        // an official SMS shortcode nor any mention of the institution/its aliases appears in the sender or text.
        if effectiveIsDeal && input.imageURLs.isEmpty && !looksLikeBareHostOrAbbrev
            && Self.isUngroundedIssuerHallucination(
                issuer: normalizedIssuer,
                hints: groundingHints,
                sourceWithSender: sourceWithSender
            ) {
            effectiveIsDeal = false
            effectiveReason = "原文与发件号均未出现「\(normalizedIssuer)」署名，已拦截疑似匿名或钓鱼短信"
        }

        // Prevent retail/pharmacy/delivery SMS (e.g., 【京东买药】【美团外卖】【抖音商城】) from being hallucinated as a payment platform.
        let combinedSourceForGuard = "\(input.text)\n\(ocrText)"
        if policy.isEnabled(.retailPaymentAttributionReject) && effectiveIsDeal && resolvedDomain == .payment && Self.isUnbackedRetailPaymentAttribution(issuer: normalizedIssuer, sourceText: combinedSourceForGuard) {
            effectiveIsDeal = false
            effectiveReason = "原文为普通零售/商品促销而非支付渠道优惠"
        }

        // Reject pure settled transaction/balance/credit-limit alerts (e.g. "尾号9043消费2600.00元，当前可用额度70685.04元")
        // that contain zero deal/promo/reward cues. Hybrid spend+promo SMS still pass.
        if effectiveIsDeal && ocrText.isEmpty && facts.isPureTransaction {
            effectiveIsDeal = false
            effectiveReason = "普通消费/交易变动提醒，无优惠或活动信息"
        }

        // Reject routine points-burn promos (e.g. "积分抵现/积分抵扣", "4800积分兑大米") that offer no net incremental subsidy.
        if policy.isEnabled(.routinePointsBurnReject) && effectiveIsDeal && Self.isRoutinePointsBurnPromo(sourceText: combinedSourceForGuard) {
            effectiveIsDeal = false
            effectiveReason = "常规消耗自有积分抵现或兑换普通商品，无额外净增量补贴"
        }

        // Reject gray-market cashout/scalper ads ("万30收支付宝", "85出208", "代操作") and social-boost spam ("帮我助力", "找搭子").
        if policy.isEnabled(.grayMarketSocialSpamReject) && effectiveIsDeal && Self.isGrayMarketOrSocialSpam(title: cleanTitleForGuard, sourceText: combinedSourceForGuard) {
            effectiveIsDeal = false
            effectiveReason = "灰产收单/黄牛代操或好友助力拉人头骚扰消息，非官方真实优惠"
        }

        // Reject ultra-short pure-text fragments (< 8 chars after stripping WeChat header, no image/URL/discount math)
        // so tiny models never hallucinate an entire fake campaign from a 2-character message like "浦发".
        if effectiveIsDeal
            && input.imageURLs.isEmpty
            && ocrText.isEmpty
            && groundingHints.extractedURLs.isEmpty
            && Self.isUltraShortTextWithoutOfferDetail(input.text) {
            effectiveIsDeal = false
            effectiveReason = "原文内容过短且无具体优惠金额、链接或图片，已拦截疑似碎片或模型幻觉"
        }

        // Reject contradictory ultra-low-confidence positive verdicts (e.g. model emits `isDeal=true, confidence=0.0`).
        let clampedConfidenceEarly = min(1.0, max(0.0, confidence))
        if effectiveIsDeal && clampedConfidenceEarly < 0.35 {
            effectiveIsDeal = false
            effectiveReason = "AI 置信度过低（\(Int((clampedConfidenceEarly * 100).rounded()))%），已拦截疑似误判"
        }

        // Enforce domain scope configured by the user.
        if effectiveIsDeal && !settings.enabledDomains.contains(resolvedDomain) {
            effectiveIsDeal = false
            effectiveReason = "所属类别「\(resolvedDomain.displayName)」当前未开启关注"
        }

        let qrPayloadSet = Set(
            detectedQRCodes
                .map { $0.payload.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        func isSubsumedByQR(_ link: String) -> Bool {
            let lowered = link.lowercased()
            return qrPayloadSet.contains(where: { $0 == lowered || $0.hasPrefix(lowered) })
        }
        var normalizedLinks = links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains(".") && !Self.isPlaceholderURL($0) && !isSubsumedByQR($0) }
        // Deterministically backfill verbatim URLs present in the source SMS/OCR when the deal is confirmed
        // and a small model omitted the link from `links` (zero hallucination risk: extracted verbatim from source).
        if policy.isEnabled(.verbatimActionBackfill) && effectiveIsDeal {
            var seenLinks = Set(normalizedLinks.map { $0.lowercased() })
            for verbatimURL in groundingHints.extractedURLs where !Self.isPlaceholderURL(verbatimURL) {
                let key = verbatimURL.lowercased()
                if isSubsumedByQR(key) { continue }
                if seenLinks.insert(key).inserted {
                    normalizedLinks.append(verbatimURL)
                }
            }
        }
        let linkSet = Set(normalizedLinks.map { $0.lowercased() })

        // Combine model-extracted codes with deterministic passphrase cues pre-extracted in `GroundedMessageFacts`
        // so Chinese passphrases and symbol-wrapped codes are never silently dropped or re-scanned.
        let groundedPassphrases = facts.explicitPassphrases
        let groundedPassphraseSet = Set(groundedPassphrases.map { $0.lowercased() })
        var combinedCodes = codes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seenCodeKeys = Set(combinedCodes.map { $0.lowercased() })
        if policy.isEnabled(.verbatimActionBackfill) {
            for extractedPassphrase in groundedPassphrases {
                let key = extractedPassphrase.lowercased()
                if seenCodeKeys.insert(key).inserted {
                    combinedCodes.append(extractedPassphrase)
                }
            }
        }

        var rawEntries: [ActionEntry] = []
        for code in combinedCodes {
            let lowered = code.lowercased()
            // Prevent URLs, URL path fragments, or OCR English brand logos (e.g., "BAXK OF CHEXA") from becoming coupon codes.
            if lowered.hasPrefix("http://")
                || lowered.hasPrefix("https://")
                || linkSet.contains(lowered)
                || normalizedLinks.contains(where: { $0.lowercased().contains(lowered) })
                || Self.isLikelyBrandOrNoiseCode(
                    code,
                    sourceText: combinedSourceForGuard,
                    knownExplicitPassphrases: groundedPassphraseSet
                ) {
                continue
            }
            let hasChinese = code.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            let isPassphrase = hasChinese || code.contains("#") || code.contains("￥") || code.contains("¥") || code.count > 16
            rawEntries.append(ActionEntry(
                kind: isPassphrase ? .passphrase : .couponCode,
                label: isPassphrase ? "口令" : "优惠码",
                value: code
            ))
        }
        for link in normalizedLinks {
            rawEntries.append(ActionEntry(
                kind: .link,
                label: "活动链接",
                value: link
            ))
        }

        // Surface embedded QR codes and poster/instruction images directly inside Redemption Entries.
        var imagesCoveredByQR = Set<String>()
        for qr in detectedQRCodes {
            imagesCoveredByQR.insert(qr.imagePath)
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "海报二维码",
                value: qr.payload,
                isShortURL: DeduplicationService.isShortURL(qr.payload),
                verifiedInSource: true,
                imagePath: qr.imagePath
            ))
        }
        for imageURL in input.imageURLs where !imagesCoveredByQR.contains(imageURL.path) {
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "活动海报 / 扫码图",
                value: "",
                isShortURL: false,
                verifiedInSource: true,
                imagePath: imageURL.path
            ))
        }

        let cleanedGuide = participationGuide.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedGuide.isEmpty {
            rawEntries.append(ActionEntry(
                kind: .steps,
                label: "参与方式",
                value: cleanedGuide
            ))
        }

        var verification = DeduplicationService.verifyActionEntries(rawEntries, sourceText: input.text, ocrText: ocrText)
        // Drop hallucinated unverified links outright across both text and image imports so fabricated URLs
        // (e.g. `https://weixin.weixin.com`) are never presented as clickable redemption links.
        // On pure-text messages (zero OCR uncertainty), also drop unverified coupon codes / passphrases.
        var filteredEntries = verification.entries.filter { entry in
            if entry.kind == .link && !entry.verifiedInSource {
                return false
            }
            if input.imageURLs.isEmpty
                && (entry.kind == .couponCode || entry.kind == .passphrase)
                && !entry.verifiedInSource {
                return false
            }
            return true
        }
        // Only AFTER unverified links are removed, drop any shorter OCR-wrapped/truncated link prefix
        // subsumed by a longer *verified* verbatim link (prevents an unverified longer model link with
        // trailing punctuation from deleting the real verbatim URL before getting dropped itself).
        let verifiedLoweredLinks = filteredEntries
            .filter { $0.kind == .link }
            .map { $0.value.lowercased() }
        filteredEntries = filteredEntries.filter { entry in
            guard entry.kind == .link else { return true }
            let lowered = entry.value.lowercased()
            return !verifiedLoweredLinks.contains(where: { $0.count > lowered.count && $0.hasPrefix(lowered) })
        }
        let stillHasUnverified = filteredEntries.contains {
            ($0.kind == .link || $0.kind == .couponCode || $0.kind == .passphrase) && !$0.verifiedInSource
        }
        verification = (filteredEntries, stillHasUnverified)

        let combinedSource = facts.combinedSource
        let sourceWithoutPublishTimestamps = facts.sourceWithoutPublishTimestamps
        let sourceHasExplicitTime = facts.hasExplicitTimeExpression
        let sourceHasDeadlineCue = facts.hasExplicitDeadlineOrMonthCue
        var parsedStart = sourceHasExplicitTime ? Self.parseDateString(startTimeRaw, role: .start) : nil
        var parsedExpire = sourceHasDeadlineCue ? Self.parseDateString(expireTimeRaw, role: .expire) : nil
        // Deterministic explicit-deadline grounding: overrides small-model month-end rounding and prioritizes
        // validity/expiry deadlines over earlier enrollment deadlines; also anchors explicit "今晚/今日" cues.
        if policy.isEnabled(.explicitDeadlineAndRollover) {
            if let explicitDeadline = facts.explicitDeadlineDate {
                if let modelExpire = parsedExpire {
                    if abs(modelExpire.timeIntervalSince(explicitDeadline)) > 2 * 3600 {
                        parsedExpire = explicitDeadline
                    }
                } else {
                    parsedExpire = explicitDeadline
                }
            }
            // Cross-year month rollover: when anchorDate is in Oct-Dec and an undated Q1 month reference
            // (e.g. "1月1日至1月31日" / "2月1日至2月28日") was parsed into the past earlier in the same calendar year,
            // roll both start and expiration forward by +1 year unless that exact past 4-digit year appears in source text.
            if let start = parsedStart {
                parsedStart = Self.rollOverCrossYearExpiryIfNeeded(
                    start,
                    anchorDate: input.receivedAt,
                    sourceText: sourceWithoutPublishTimestamps
                )
            }
            if let expire = parsedExpire {
                parsedExpire = Self.rollOverCrossYearExpiryIfNeeded(
                    expire,
                    anchorDate: input.receivedAt,
                    sourceText: sourceWithoutPublishTimestamps
                )
            }
            // Never display a start time equal to or after the expiration time (common 3B artifact on "12月31日前").
            if let start = parsedStart, let expire = parsedExpire, start >= expire {
                parsedStart = nil
            }
        }
        let effectiveRawTime = sourceHasDeadlineCue ? rawTimeText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let clampedConfidence = min(1.0, max(0.0, confidence))
        let needsReview = effectiveIsDeal && (
            clampedConfidence < 0.72
            || verification.hasUnverifiedCodeOrLink
            || (parsedExpire == nil && verification.entries.isEmpty)
        )

        // Guard against small-model false-positive `isCompletionNotice` on ordinary voucher/birthday drops
        // so unrelated active campaigns are never prematurely marked 100% complete.
        let effectiveIsCompletionNotice = policy.isEnabled(.completionNoticeCueGuard)
            ? (isCompletionNotice && facts.hasExplicitCompletionNoticeCue)
            : isCompletionNotice

        var resolvedOfferKind = OfferKind.fromModelOutput(offerKindRaw)
        let modelTiers = Self.parseTiers(from: tiersSummary)
        let deterministicTiers = facts.deterministicTiers
        let parsedTiers: [CampaignTier] = {
            guard policy.isEnabled(.campaignFieldBackfill), deterministicTiers.count >= 2 else { return modelTiers }
            let modelTargets = modelTiers.compactMap { Self.safeTargetKey($0.targetValue) }
            let detTargets = deterministicTiers.compactMap { Self.safeTargetKey($0.targetValue) }
            if modelTargets.count != modelTiers.count || modelTargets != detTargets {
                return deterministicTiers
            }
            // Targets match: prefer whichever reward description is richer (retains concrete amount + noun).
            return zip(modelTiers, deterministicTiers).map { modelTier, detTier in
                let chosenReward = detTier.rewardDescription.count >= modelTier.rewardDescription.count
                    ? detTier.rewardDescription
                    : modelTier.rewardDescription
                return CampaignTier(targetValue: detTier.targetValue, rewardDescription: chosenReward)
            }
        }()
        let hasDirectRedeemCode = verification.entries.contains { $0.kind == .couponCode || $0.kind == .passphrase }
        if policy.isEnabled(.offerKindNormalization) && effectiveIsDeal && resolvedOfferKind == .campaign {
            if Self.shouldNormalizeCampaignToReward(
                sourceText: combinedSource,
                hasDirectRedeemCode: hasDirectRedeemCode,
                isCompletionNotice: effectiveIsCompletionNotice,
                targetValue: max(0, targetValue),
                tiersCount: parsedTiers.count
            ) {
                resolvedOfferKind = .reward
            }
        } else if policy.isEnabled(.offerKindNormalization) && effectiveIsDeal && resolvedOfferKind == .reward && !hasDirectRedeemCode && !effectiveIsCompletionNotice && !facts.hasExplicitCompletionNoticeCue {
            // Promote enrollment-gated spend-progression, English enroll-and-spend, flight-count,
            // and mileage-accumulation tasks to Campaign.
            let isSpendEnrollmentCampaign = combinedSource.contains("报名")
                && (combinedSource.contains("消费进阶") || combinedSource.contains("累计消费") || combinedSource.contains("消费达标") || combinedSource.contains("刷卡达标"))
            let isEnglishSpendEnrollmentCampaign = combinedSource.range(
                of: #"(?:\b(?:enroll|register)\b[^\n]{0,40}\bspend\b[^\n]{0,20}(?:\$|USD|US\$|¥|CNY|RMB)?\s*\d|\bspend\s+(?:at\s+least\s+)?(?:\$|USD|US\$|¥|CNY|RMB)\s*\d[\d,]*(?:\.\d+)?[^\n]{0,100}\b(?:statement\s+credit|cash\s*back|bonus\s+(?:points|miles)|credit)\b)"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            let isFlightOrMileageAccumulationCampaign = combinedSource.range(
                of: #"(?:(?:报名[^\n]{0,12})?(?:乘坐|搭乘|实飞|飞行)[^\n]{0,16}(?:满|达)\s*\d+\s*(?:次|个?航段|段)|飞满\s*\d+\s*(?:次|个?航段|段)|(?:刷卡|乘机|定级|消费)?累计[^\n]{0,8}(?:满|达)?\s*\d[\d,\.]*\s*(?:万|千)?\s*(?:公里|里程|积分|个?航段))"#,
                options: .regularExpression
            ) != nil
            let titleAndBenefit = "\(title) \(benefitSummary)"
            let looksLikeAlreadyEarnedOrInstant = titleAndBenefit.range(
                of: #"(已达标|已发放|已入账|已领取|已获得|待领取|领取提醒|即将过期|到期提醒|过期提醒|1分购|0元购|0\.01元|随机立减|随机减|即减|即減|直减)"#,
                options: .regularExpression
            ) != nil
            // Policy A: check both model summary and raw source text so small 3B models that omit "累计"/"每月"
            // in their short title still promote genuine progress-tracked tasks (cumulative spend/counts,
            // recurring periodic tasks, invited spend offers, multi-tier ladders, AUM/ranking) to Campaign,
            // while never promoting bare one-shot single-transaction instant discounts.
            let progressTrackedText = "\(titleAndBenefit)\n\(combinedSource)"
            let hasInvitedSpendTask = combinedSource.range(of: #"(?:邀约|受邀)"#, options: .regularExpression) != nil
                && combinedSource.range(of: #"(?:消费|刷卡|支付)满\s*\d[\d,\.]*"#, options: .regularExpression) != nil
            let isFutureSpendOrTaskCampaign = !looksLikeAlreadyEarnedOrInstant && (
                parsedTiers.count >= 2
                || hasInvitedSpendTask
                || progressTrackedText.range(
                    of: #"(?:(?:消费|刷卡|支付|交易)达标|累计[^\n，,。；;]{0,8}(?:满|达)\s*\d[\d,\.]*|每[个]?[周月日]累计|每[个]?[周月日][^\n，,。；;]{0,16}(?:消费|刷卡|支付|满)\s*\d[\d,\.]*|每周[一二三四五六日天][^\n，,。；;]{0,16}满\s*\d[\d,\.]*|资产提升|升金有礼|消费排名)"#,
                    options: .regularExpression
                ) != nil
            )
            if isSpendEnrollmentCampaign || isEnglishSpendEnrollmentCampaign || isFlightOrMileageAccumulationCampaign || isFutureSpendOrTaskCampaign {
                resolvedOfferKind = .campaign
            }
        }

        let campaignDetails: CampaignDetails?
        var suggestedCampaignLifecycle: CampaignLifecycle = .inProgress
        if effectiveIsDeal && resolvedOfferKind == .campaign {
            var recurrence = CampaignRecurrence.fromModelOutput(recurrenceRaw)
            if policy.isEnabled(.campaignFieldBackfill) {
                let hasMonthlyCampaignPhrase = combinedSource.range(
                    of: #"(?<![次当每上下本])月月(?![底末初])"#,
                    options: .regularExpression
                ) != nil
                let hasExplicitRecurringCue = combinedSource.contains("每月")
                    || combinedSource.contains("每个月")
                    || hasMonthlyCampaignPhrase
                    || combinedSource.contains("每周")
                    || combinedSource.contains("每日")
                    || combinedSource.contains("每天")
                    || combinedSource.contains("每期")
                let hasSingleMonthCue = combinedSource.contains("本月")
                    || combinedSource.contains("当月")
                    || combinedSource.range(of: #"(?<!每)\d{1,2}月(?!底前.*每月)"#, options: .regularExpression) != nil
                if recurrence == .monthly && !hasExplicitRecurringCue && hasSingleMonthCue {
                    recurrence = .oneTime
                } else if recurrence == .oneTime && hasExplicitRecurringCue {
                    // Deterministic recurrence backfill when a campaign was promoted from reward (empty recurrenceRaw)
                    // or a small model defaulted a recurring phrase ("每个月"/"每周四"/"每日") to one_time.
                    if combinedSource.range(of: #"(?:每月|每个月)(?!限\d|最高)"#, options: .regularExpression) != nil
                        || hasMonthlyCampaignPhrase {
                        recurrence = .monthly
                    } else if combinedSource.range(of: #"每周[一二三四五六日天]?|每周(?!限\d|最高)"#, options: .regularExpression) != nil {
                        recurrence = .weekly
                    } else if combinedSource.range(of: #"(?:每日|每天)(?!限\d|最高)"#, options: .regularExpression) != nil {
                        recurrence = .daily
                    }
                }
            }

            var unit = ProgressUnit.fromModelOutput(progressUnitRaw)
            let cleanTarget = max(0, targetValue)
            let maxTierTarget = parsedTiers.map(\.targetValue).max() ?? 0
            var effectiveTarget = max(cleanTarget, maxTierTarget)

            // Deterministic fallback when small on-device models omit `targetValue` (0/-1), omit `progressUnit`,
            // mistake the reward bonus miles/amount for the threshold (e.g., "乘机满2次赠2000里程" -> 2000 instead of 2),
            // or pick a lower tier despite explicit spend/count thresholds in the raw message.
            if policy.isEnabled(.campaignFieldBackfill) {
                if let fallback = facts.deterministicTarget {
                    if effectiveTarget <= 0 {
                        effectiveTarget = fallback.targetValue
                        unit = fallback.unit
                    } else {
                        if unit == .checklist || (fallback.unit == .usd && unit == .cny && abs(fallback.targetValue - effectiveTarget) < 1e-6) {
                            unit = fallback.unit
                        } else if fallback.unit == .count && (unit == .points || unit == .cny) && effectiveTarget > fallback.targetValue * 10 {
                            let rewardClausePattern = "(?:赠|赠送|送|返|奖|获得|额外赠|额外送)\\s*\(Int(effectiveTarget))\\s*(?:金鹏|凤凰知音|东方万里行|明珠|白鹭)?(?:里程|积分|积点|分|公里)"
                            if combinedSource.range(of: rewardClausePattern, options: .regularExpression) != nil {
                                unit = .count
                                effectiveTarget = fallback.targetValue
                            }
                        } else if fallback.unit == .count && unit == .cny && effectiveTarget > 0 {
                            // Guard composite count campaigns ("满6笔，每笔满20元") where a small model mistakes
                            // the per-transaction minimum (20元) for the cumulative spend target.
                            let perTxnMinPattern = "(?:每笔|单笔)(?:消费|刷卡|支付)?(?:满|达|≥|>=|不少于|不低于)?\\s*\(Int(effectiveTarget))\\s*(?:元|人民币|CNY|RMB)"
                            if combinedSource.range(of: perTxnMinPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                                unit = .count
                                effectiveTarget = fallback.targetValue
                            }
                        }
                        if fallback.unit == unit && fallback.targetValue > effectiveTarget && fallback.isMultiTierMax {
                            effectiveTarget = fallback.targetValue
                        }
                    }
                }
                // Detect mileage/points accumulation targets (e.g., "刷卡累计1500里程获赠500里程") so they show as miles/points rather than ¥.
                let isMilesOrPointsTarget = combinedSource.range(
                    of: #"(累计|满|达|刷卡)\s*\d[\d,\.]*\s*(里程|积分|积点)"#,
                    options: .regularExpression
                ) != nil
                let hasMoneySpendTarget = combinedSource.range(
                    of: #"(累计|消费|单笔|实付)?\s*(满|达)\s*\d[\d,\.]*\s*(万|千)?\s*(元|美元|USD)"#,
                    options: .regularExpression
                ) != nil
                if effectiveTarget > 0 && isMilesOrPointsTarget && !hasMoneySpendTarget {
                    unit = .points
                }
                // Sanity correction: spend targets like "单笔消费满100元" / 1500 / 5000 are currency amounts, not transaction counts.
                let hasExplicitCountTarget = combinedSource.range(
                    of: #"(累计|消费|支付|交易|刷卡|满|达)\s*\d+\s*[笔次]"#,
                    options: .regularExpression
                ) != nil
                if unit == .count && (effectiveTarget >= 200 || (hasMoneySpendTarget && !hasExplicitCountTarget)) {
                    let isUSDSource = combinedSource.contains("USD") || combinedSource.contains("美元") || combinedSource.contains("$")
                    unit = isUSDSource ? .usd : .cny
                }
                // Sanity correction: small action/bill-view counts (e.g., target=1 for "查看账单") are counts, not ¥1.
                let hasSmallMoneyCue = combinedSource.range(of: #"(满|达|实付|消费)\s*[1-5](\.\d+)?\s*元|[1-5]元购"#, options: .regularExpression) != nil
                let hasActionCountCue = combinedSource.contains("查看账单")
                    || combinedSource.contains("打卡")
                    || combinedSource.contains("签到")
                    || combinedSource.contains("登录")
                    || combinedSource.range(of: #"\d+\s*[笔次]"#, options: .regularExpression) != nil
                if unit == .cny && effectiveTarget > 0 && effectiveTarget <= 5 && hasActionCountCue && !hasSmallMoneyCue {
                    unit = .count
                }
            }
            // Campaigns with no numeric threshold should display as checklist rather than "¥0 / ¥0".
            let resolvedUnit: ProgressUnit
            if effectiveTarget <= 0 && parsedTiers.isEmpty && (unit == .cny || unit == .usd) {
                resolvedUnit = .checklist
            } else if effectiveTarget > 0 && unit == .checklist {
                let isUSDSource = combinedSource.contains("USD") || combinedSource.contains("美元") || combinedSource.contains("$")
                resolvedUnit = isUSDSource ? .usd : .cny
            } else {
                resolvedUnit = unit
            }

            let cleanedReward = rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveRewardDescription: String = {
                if !cleanedReward.isEmpty {
                    // When a multi-tier campaign's summary omits a concrete reward figure (note: calendar dates
                    // like "次月15日前" contain digits that are NOT reward amounts!), prefer the top tier's
                    // concrete reward so users see the actual payout figure.
                    let hasRewardAmountCue = cleanedReward.range(
                        of: #"(?:\$|¥|USD\s*|US\$\s*)?\d+(?:\.\d+)?\s*(?:元|美元|USD|%|折|里程|积分|积点|倍|张|份|次)"#,
                        options: [.regularExpression, .caseInsensitive]
                    ) != nil
                    if policy.isEnabled(.campaignFieldBackfill), !hasRewardAmountCue, let topTierReward = parsedTiers.last?.rewardDescription, !topTierReward.isEmpty {
                        return topTierReward
                    }
                    return cleanedReward
                }
                if policy.isEnabled(.campaignFieldBackfill), let topTierReward = parsedTiers.last?.rewardDescription, !topTierReward.isEmpty {
                    return topTierReward
                }
                return benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            let effectivePayoutTiming: String = {
                let cleaned = payoutTiming.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return cleaned }
                guard policy.isEnabled(.campaignFieldBackfill) else { return "" }
                // Backfill explicit payout timing clause from source text if a promoted campaign bypassed 2B campaign schema.
                if let regex = try? NSRegularExpression(
                    pattern: #"((?:次月\d{1,2}日|次月月底|活动结束后\d+个?(?:工作日|自然日|天)|达标后\d+个?(?:工作日|天))[^\n，,。；;]{0,12}(?:入账|到账|发放|领取))"#
                ),
                   let match = regex.firstMatch(in: combinedSource, range: NSRange(combinedSource.startIndex..<combinedSource.endIndex, in: combinedSource)),
                   let r = Range(match.range(at: 1), in: combinedSource) {
                    return String(combinedSource[r])
                }
                return ""
            }()
            let requiresEnrollment = combinedSource.contains("报名")
                || combinedSource.range(of: #"\benroll\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            suggestedCampaignLifecycle = (requiresEnrollment && !effectiveIsCompletionNotice) ? .pendingEnrollment : .inProgress

            let inferredRules = TransactionCampaignMatcher.inferDefaultRules(
                from: combinedSource,
                conditions: conditions,
                progressUnit: resolvedUnit
            )

            campaignDetails = CampaignDetails(
                recurrence: recurrence,
                recurrenceNote: recurrence == .oneTime ? "" : recurrenceNote.trimmingCharacters(in: .whitespacesAndNewlines),
                progressUnit: resolvedUnit,
                currentValue: 0,
                targetValue: effectiveTarget,
                tiers: parsedTiers,
                rewardDescription: effectiveRewardDescription,
                payoutTiming: effectivePayoutTiming,
                periodKey: CampaignCalendar.periodKey(for: recurrence, date: input.receivedAt),
                autoMatchRules: inferredRules
            )
        } else {
            campaignDetails = nil
        }

        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedBenefit = benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedConditions = conditions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let resolvedRegionScope = RegionExtractor.extract(
            issuerName: normalizedIssuer,
            title: cleanedTitle,
            benefitSummary: cleanedBenefit,
            conditions: cleanedConditions,
            rawText: input.text,
            ocrText: ocrText
        )

        return DealAnalysisResult(
            isDeal: effectiveIsDeal,
            offerKind: resolvedOfferKind,
            campaignDetails: campaignDetails,
            suggestedCampaignLifecycle: suggestedCampaignLifecycle,
            isCompletionNotice: effectiveIsCompletionNotice,
            completedCampaignHint: effectiveIsCompletionNotice ? completedCampaignHint.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            confidence: clampedConfidence,
            reason: effectiveReason,
            issuerName: normalizedIssuer,
            domain: resolvedDomain,
            title: cleanedTitle,
            benefitSummary: cleanedBenefit,
            regionScope: resolvedRegionScope,
            conditions: cleanedConditions,
            startTime: parsedStart,
            expireTime: parsedExpire,
            rawTimeText: effectiveRawTime,
            actionEntries: verification.entries,
            needsReview: needsReview,
            ocrText: ocrText,
            providerName: providerName
        )
    }

    // MARK: - Deterministic Guardrail Predicates & Parsers

    /// Deterministically identifies pure bank/payment transaction alerts (spend, refund, balance, credit limit,
    /// repayment, bill notices) that carry ZERO deal, reward, discount, rebate, or campaign cues.
    /// Hybrid messages that append an offer/campaign footer (e.g. "消费500元...【活动】本月消费满3000返100元")
    /// or instant discount ("随机立减5元") always return `false` so real deals are never dropped.
    /// Shared Stage-1 triage pre-filter: resolves pure transaction/balance alerts deterministically
    /// without consuming LLM tokens, returning only remaining items for Apple FM or Cloud triage.
    static func partitionPureTransactionTriageItems(
        _ items: [(sender: String, text: String)]
    ) -> (
        finalResults: [Result<Bool, Error>?],
        llmIndices: [Int],
        llmItems: [(sender: String, text: String)]
    ) {
        var finalResults: [Result<Bool, Error>?] = Array(repeating: nil, count: items.count)
        var llmIndices: [Int] = []
        var llmItems: [(sender: String, text: String)] = []
        for (idx, item) in items.enumerated() {
            if isPureTransactionNotification(sender: item.sender, text: item.text) {
                finalResults[idx] = .success(false)
            } else {
                llmIndices.append(idx)
                llmItems.append(item)
            }
        }
        return (finalResults, llmIndices, llmItems)
    }

    public static func isPureTransactionNotification(sender: String, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // 0. Settled WeChat Pay / payment-platform receipt cards (e.g. "标题：已支付¥146.20 / 使用中信银行信用卡(3446)支付¥146.20 / 优惠中信10元立减金优惠10.00元").
        // Even though the already-applied receipt line mentions "优惠/立减金", this is a past payment receipt — NOT a future offer or expiry alert.
        let isSettledPaymentReceiptCard = trimmed.range(
            of: #"标题：\s*(?:已支付|付款成功|支付成功|微信支付凭证|交易成功)"#,
            options: .regularExpression
        ) != nil
        if isSettledPaymentReceiptCard {
            let hasFutureActionableOfferCue = trimmed.range(
                of: #"(?:即将过期|到期提醒|即将失效|待领取|待领|免费领|领券|领取|报名|达标|抽奖|活动期|满\d+(?:\.\d+)?元?[减返])"#,
                options: .regularExpression
            ) != nil
            if !hasFutureActionableOfferCue {
                return true
            }
        }

        // 1. Any explicit deal / reward / discount / campaign / perk / mileage cue disqualifies pure-transaction rejection.
        let dealCuePattern = #"(?:优惠|满减|立减|随机减|满\d+(?:\.\d+)?元?[减返]|立减金|刷卡金|消费金|红包|返现|返利|代金券|优惠券|抵扣券|免单|免费领|领取|领券|抽奖|中奖|达标|报名|活动|特惠|补贴|免息|多倍积分|双倍积分|翻倍|赠|送|礼遇|权益|贵宾厅|接送机|折扣|\d+(?:\.\d+)?折|里程|cash\s*back|statement\s*credit|rebate|voucher|coupon|bonus\s*(?:points|miles)|reward|offer|promo|discount)"#
        if trimmed.range(of: dealCuePattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }

        // 2. Directly recognized as a settled spend/refund transaction alert by `TransactionExtractorService`.
        if TransactionExtractorService.extract(
            sender: sender,
            text: trimmed,
            receivedAt: Date(),
            sourceMessageID: "tx-guard"
        ) != nil {
            return true
        }

        // 3. Routine balance / credit-limit / repayment / bill / transfer / declined alerts without deal cues.
        let hasBankCardOrAccountCue = trimmed.range(
            of: #"(?:尾号\s*\d{4}|信用卡|龙卡|借记卡|储蓄卡|贷记卡|银行卡|账户|一卡通)"#,
            options: .regularExpression
        ) != nil
        let hasRoutineAlertCue = trimmed.range(
            of: #"(?:当前可用额度|可用信用额度|活期余额|账户余额|消费\s*\d|支出\s*\d|扣款\s*\d|还款成功|自动还款|本期账单|账单已出|应还款额|到期还款日|最低还款|转入\s*\d|存入\s*\d|交易失败|余额不足)"#,
            options: .regularExpression
        ) != nil
        return hasBankCardOrAccountCue && hasRoutineAlertCue
    }

    /// Rejects routine points-burn marketing (e.g., "积分抵现金/积分抵扣", "4800积分兑大米/牙膏") that asks the user
    /// to spend their own points without extra bank subsidy, while preserving bonus-point campaigns, expiry alerts,
    /// symbolic-cost rebates (e.g., "6积分兑乘车券享返现"), and premium travel/health perks.
    public static func isRoutinePointsBurnPromo(sourceText: String) -> Bool {
        // Core net-positive subsidy or urgent expiry cues that override even points-offset mentions.
        let hasNetPositiveOrUrgentCue = sourceText.range(
            of: #"(加赠|加送|额外送|额外赠|再送|再赠|多送|额外返|双倍积分|多倍积分|\d+倍积分|赠\d*里程|送里程|即将到期|到期提醒|零点到期|满\d+(?:\.\d+)?元?[返减]\d+|满\d+元?立减|立减金|刷卡金|返现|笔笔返|消费券|免费兑换)"#,
            options: .regularExpression
        ) != nil
        if hasNetPositiveOrUrgentCue {
            return false
        }

        // 1. Standard points-for-cash offset promos ("积分抵现", "积分抵现金", "积分抵扣", "积分当钱花").
        // Evaluated BEFORE generic coupon/perk exemptions so offset spam mentioning "优惠券" is still rejected.
        let isPointsOffset = sourceText.range(
            of: #"(积分抵现金|积分抵现|积分抵扣|积分当钱花|1000积分抵1元)"#,
            options: .regularExpression
        ) != nil
        if isPointsOffset {
            return true
        }

        // High-value non-mall perks (annual fee waivers, hotels, mileage, airport/rail lounges, healthcare)
        // and explicitly discounted voucher redemptions are worth surfacing.
        let hasHighValuePerkOrDiscountedVoucherCue = sourceText.range(
            of: #"(兑里程|兑换[^\n]{0,10}里程|年费|酒店|房晚|高铁|机场|贵宾厅|接送机|体检|洁牙|洗牙|机票|半价|\d+(?:\.\d+)?折|特惠兑|优惠兑|立减券|代金券|优惠券)"#,
            options: .regularExpression
        ) != nil
        if hasHighValuePerkOrDiscountedVoucherCue {
            return false
        }

        // 2. General high-points (>= 1,000 points or N万 points) routine mall goods exchange without
        // any bonus/discount/cash-subsidy/high-value-perk cue (covers all physical catalog items).
        let isHighPointsGoodsExchange = sourceText.range(
            of: #"(?:\d[\d,]{3,}|\d{1,3}(?:\.\d+)?万)\s*(?:信用卡|银行|消费|账户|个人)?积分\s*(?:即可|可|就能)?(?:兑换|兑|换购)"#,
            options: .regularExpression
        ) != nil
        return isHighPointsGoodsExchange
    }

    /// Prevents retail/pharmacy/delivery ads (e.g. 【京东买药】【抖音商城】【美团外卖】) from being misattributed to
    /// an affiliated payment channel (京东支付/抖音支付/美团支付) when the message contains no payment-channel mention.
    public static func isUnbackedRetailPaymentAttribution(issuer: String, sourceText: String) -> Bool {
        let retailPaymentChannels = ["京东支付", "美团支付", "抖音支付"]
        guard retailPaymentChannels.contains(issuer) else { return false }
        if sourceText.contains(issuer) { return false }
        let hasPaymentContext = sourceText.range(
            of: #"(支付|付款|买单|立减金|刷卡金|银行卡|信用卡|借记卡|绑卡|收银台)"#,
            options: .regularExpression
        ) != nil
        return !hasPaymentContext
    }

    /// Rejects missing or generic non-institution issuer names typical of fake "积分清零" phishing SMS.
    public static func isGenericOrSuspiciousIssuer(_ rawIssuer: String) -> Bool {
        let compact = rawIssuer
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard !compact.isEmpty else { return true }
        let blocked: Set<String> = [
            "银行", "信用卡", "卡组织", "支付平台", "航司", "航空公司",
            "用户通知", "系统通知", "扣除提示", "余额变动", "积分通知",
            "品兑好货", "积分商城", "未知", "未知银行", "未知机构", "未注明机构", "其他",
            "星驿付", "中付", "银盛", "云银（中付/银盛）", "云银", "拉卡拉", "盛付通", "合利宝", "嘉联支付"
        ]
        if blocked.contains(compact) {
            return true
        }
        // Reject unbranded generic center/notification placeholders (e.g. "积分服务中心", "权益中心提醒")
        // and bare region+card placeholders (e.g. "湖南信用卡", "安徽储蓄卡") without a real bank name.
        if IssuerRegistry.matchKnownIssuer(rawIssuer: compact) == nil {
            let genericPatterns = ["服务中心", "权益中心", "积分中心", "兑换中心", "客服中心", "中心提醒", "官方通知"]
            if genericPatterns.contains(where: { compact.hasSuffix($0) || compact == $0 }) {
                return true
            }
            if compact.range(
                of: #"^(?:北京|上海|深圳|广州|杭州|南京|成都|武汉|重庆|天津|苏州|厦门|宁波|青岛|大连|江苏|浙江|广东|福建|山东|四川|湖北|湖南|河南|河北|陕西|辽宁|安徽|黑龙江|吉林|山西|广西|云南|贵州|江西|海南|西藏|新疆|宁夏|青海|甘肃|内蒙古)[省市]?(?:信用卡|储蓄卡|借记卡|银行卡|卡)$"#,
                options: .regularExpression
            ) != nil {
                return true
            }
        }
        return false
    }

    /// Deterministically identifies gray-market POS cashout / scalper proxy ads ("万30收支付宝", "85出208立减金",
    /// "私发链接代操作") and social-boost harassment ("帮我助力", "找搭子", "邀好友助力").
    public static func isGrayMarketOrSocialSpam(title: String, sourceText: String) -> Bool {
        let combined = "\(title)\n\(sourceText)"
        let grayMarketPattern = #"(?:万\s*\d{1,3}\s*(?:收|出|扫|刷|代|收单|收支|收支付宝|收微信)|代操作|私发(?:给你)?一个?链接|私聊我办|\d{2,3}\s*出\s*\d{2,3}\s*(?:致富宝|支付宝|微信|立减|券))"#
        if combined.range(of: grayMarketPattern, options: .regularExpression) != nil {
            return true
        }
        let socialBoostPattern = #"(?:帮我助力|求助力|点一下助力|点击助力同享|邀好友助力|好友助力|找搭子|帮我点一下|砍一刀)"#
        if combined.range(of: socialBoostPattern, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Returns true when a pure-text message (after removing `【微信群/订阅号：...】` headers and whitespace)
    /// is under 8 characters AND carries no concrete numeric discount/amount (e.g. "浦发", "工银微信信用卡"),
    /// preventing small on-device models from fabricating entire campaigns out of 2-character chat fragments.
    public static func isUltraShortTextWithoutOfferDetail(_ text: String) -> Bool {
        let stripped = text
            .components(separatedBy: .newlines)
            .filter {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("【微信群：") && !t.hasPrefix("【微信订阅号：")
            }
            .joined()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        if stripped.isEmpty { return true }
        if stripped.count >= 8 { return false }
        let hasConcreteDiscountMath = stripped.range(
            of: #"(?:\d+(?:\.\d+)?\s*[-—减返]\s*\d+(?:\.\d+)?|\d+(?:\.\d+)?\s*元)"#,
            options: .regularExpression
        ) != nil
        return !hasConcreteDiscountMath
    }

    /// Rolls a past Q1 expiration date (Jan–Mar) forward by +1 year when `anchorDate` is in Q4 (Oct–Dec)
    /// and the source text does NOT explicitly specify that past 4-digit year.
    public static func rollOverCrossYearExpiryIfNeeded(
        _ expire: Date,
        anchorDate: Date,
        sourceText: String
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let anchorComps = calendar.dateComponents([.year, .month], from: anchorDate)
        let expireComps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: expire)
        guard let anchorYear = anchorComps.year,
              let anchorMonth = anchorComps.month,
              let expireYear = expireComps.year,
              let expireMonth = expireComps.month else {
            return expire
        }
        guard anchorMonth >= 10,
              expireYear == anchorYear,
              expireMonth <= 3,
              anchorDate.timeIntervalSince(expire) > 60 * 86_400 else {
            return expire
        }
        // Only roll forward when the source text did NOT explicitly pin that exact past 4-digit year.
        let explicitPastYearPattern = "\(expireYear)\\s*(?:年|[-/\\.])\\s*0?\(expireMonth)"
        if sourceText.range(of: explicitPastYearPattern, options: .regularExpression) != nil {
            return expire
        }
        var rolled = expireComps
        rolled.year = expireYear + 1
        return calendar.date(from: rolled) ?? expire
    }

    /// Detects unmistakable campaign-completion reward notifications that deliver an explicit redemption code
    /// or require manual claiming before a deadline (with zero auto-credited / no-action phrases),
    /// used to guard against quantized-KV false rejections (`auto_credited_notice`).
    public static func isUnmistakableCompletionRewardWithManualAction(
        sender: String,
        sourceText: String
    ) -> Bool {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Never rescue true auto-credited notices, personal bragging posts, or excluded ad/noise classes.
        let excludedPattern = #"(?:自动入账|自动打入|已自动|无需任何操作|无需手动领取|无需领取|无需操作|已领取成功|刚才已领|美滋滋|办新卡|升级白金|提额|分期|借款|贷款|保险|理财|基金|验证码)"#
        if trimmed.range(of: excludedPattern, options: .regularExpression) != nil {
            return false
        }

        // Must carry an explicit campaign-completion cue AND an explicit redemption code or manual claim/redeem prompt.
        guard hasExplicitCompletionNoticeCue(in: trimmed) else { return false }
        let manualClaimOrCodePattern = #"(?:(?:兑换码|券码|激活码)[^\n]{0,6}[A-Za-z0-9\-]{5,}|请于[^\n]{0,24}(?:领取|兑换)|请登录[^\n]{0,24}(?:领取|兑换)|点击领取)"#
        guard trimmed.range(of: manualClaimOrCodePattern, options: .regularExpression) != nil else {
            return false
        }

        // Must be grounded to a known target institution (either via official SMS shortcode or text mention).
        return IssuerRegistry.matchSenderShortcode(sender) != nil
            || IssuerRegistry.findFirstKnownIssuer(in: trimmed) != nil
    }

    /// Detects LLM-hallucinated institution names on pure-text messages that carry no official SMS shortcode
    /// and no mention of the institution (or any of its known aliases/apps) anywhere in sender or text.
    /// Open-world unseen real institutions still pass as long as their name (or brand stem) appears in source.
    public static func isUngroundedIssuerHallucination(
        issuer: String,
        hints: MessageGroundingHints,
        sourceWithSender: String
    ) -> Bool {
        if let senderIssuer = hints.senderIssuer, senderIssuer.canonicalName == issuer {
            return false
        }
        // Official bank/payment URL host in forwarded WeChat links (e.g. `rmb.pingan.com.cn`, `/huaxing/`) grounds the issuer!
        if let urlIssuer = IssuerRegistry.matchOfficialURLHost(in: sourceWithSender),
           urlIssuer.canonicalName == issuer {
            return false
        }
        let lowered = sourceWithSender.lowercased()
        let compactLowered = lowered.replacingOccurrences(of: " ", with: "")

        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: issuer) {
            var cues = [known.canonicalName] + known.aliases
            for suffix in ["信用卡", "银行", "航空", "支付"] where known.canonicalName.hasSuffix(suffix) {
                let stem = String(known.canonicalName.dropLast(suffix.count))
                if stem.count >= 2 && stem != "中国" {
                    cues.append(stem)
                }
            }
            for cue in cues {
                let c = cue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard c.count >= 2 else { continue }
                if lowered.contains(c) || compactLowered.contains(c.replacingOccurrences(of: " ", with: "")) {
                    return false
                }
            }
            return true
        }

        let clean = issuer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count >= 2 else { return true }
        if lowered.contains(clean) || compactLowered.contains(clean.replacingOccurrences(of: " ", with: "")) {
            return false
        }
        for suffix in ["信用卡", "银行", "航空", "airlines", "airways", "bank"] where clean.hasSuffix(suffix) {
            let stem = String(clean.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if stem.count >= 2 && stem != "中国" && lowered.contains(stem) {
                return false
            }
        }
        return true
    }

    /// Deterministic guard correcting small-model (3B) over-classification of instant vouchers/earned perks as campaigns.
    public static func shouldNormalizeCampaignToReward(
        sourceText: String,
        hasDirectRedeemCode: Bool,
        isCompletionNotice: Bool,
        targetValue: Double,
        tiersCount: Int
    ) -> Bool {
        // 1. Any message delivering a concrete coupon code / passphrase or announcing campaign completion is directly redeemable.
        if hasDirectRedeemCode || isCompletionNotice {
            return true
        }

        // Progress-tracked campaign cues (Policy A): enrollment/invitation, cumulative progression,
        // recurring periodic rules, count/flight/mileage accumulation, multi-tier ladders, AUM/ranking, or spend-to-draw lotteries.
        let hasProgressTrackedCampaignCue = tiersCount >= 2 || sourceText.range(
            of: #"(?:报名|邀约|受邀|登记参与|消费进阶|累计|达标|挑战赛|挑战|笔笔返|笔笔享|消费排名|资产提升|升金有礼|每[个]?[周月日期]|每天|每周[一二三四五六日天]|月月刷|月月达标|月月笔笔|(?:满|达)\s*\d+\s*(?:笔|次|个?航段|段)|消费满\s*\d[\d,\.]*\s*元?\s*抽|\benroll\b|\bregister\s+and\s+spend\b|\bspend\s+(?:at\s+least\s+)?(?:\$|USD|US\$|¥|CNY|RMB)?\s*\d)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        // 1b. Direct passphrase-claim instant voucher (e.g. "搜索口令：... 即可直接领取满20减10元立减金")
        // without enrollment or recurring/cumulative spend tasks is a Reward, not a Campaign.
        let hasDirectPassphraseClaim = sourceText.range(
            of: #"(搜索口令|复制口令|口令[：:]|直接领取[^\n]{0,16}(立减金|代金券|优惠券|红包))"#,
            options: .regularExpression
        ) != nil
        if hasDirectPassphraseClaim && !hasProgressTrackedCampaignCue {
            return true
        }

        // 2. Policy A: one-shot instant checkout/recharge/repayment discounts or single-tx rebates
        //    with NO enrollment, NO accumulation, NO recurrence, and NO multi-tier ladder -> Reward.
        let looksLikeOneShotInstantDiscount = sourceText.range(
            of: #"(?:随机立减|随机减|即减|即減|直减券|直减|充值满|还款满|签账满|簽賬滿|实付满\s*\d[\d,\.]*\s*元?\s*(?:立减|减)|单笔(?:线上)?消费满\s*\d[\d,\.]*\s*(?:元|港币|HK\$|美元)?\s*(?:返|减|立减|即减)|消费满\s*\d[\d,\.]*\s*(?:元|港币|HK\$|美元)?\s*(?:随机|立减|即减|即減))"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        if looksLikeOneShotInstantDiscount && !hasProgressTrackedCampaignCue {
            return true
        }

        // 3. Check whether the text asks the user to complete a future spend/enrollment task (Chinese & English).
        // Do NOT match bare "statement credit" since delivered credit notifications are Rewards, not Campaigns.
        let requiresFutureTask = hasProgressTrackedCampaignCue || sourceText.range(
            of: #"(?:消费满\s*\d+|单笔满\s*\d+|满\s*\d+.*返|满\s*\d+.*减|缴存即可)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        // 4. Already-earned / delivered / expiring perks and instant one-click redemptions -> Reward.
        let alreadyEarnedOrInstant = sourceText.range(
            of: #"(已达标|已满足.*条件|优惠券到账|已到账|可享无限次|尚未使用|待领取|待使用|里程将在.*到期|积分.*到期|1分起购|0元购|老客回馈.*红包|积分兑|积分抵现|积分抵扣)"#,
            options: .regularExpression
        ) != nil
        if alreadyEarnedOrInstant && !requiresFutureTask {
            return true
        }

        // 5. Zero-threshold, non-tiered items without any enrollment/spend/recurring cues are instant rewards.
        if targetValue <= 0 && tiersCount == 0 && !requiresFutureTask {
            return true
        }

        return false
    }

    public static func parseTiers(from rawList: [String]) -> [CampaignTier] {
        var tiers: [CampaignTier] = []
        for raw in rawList {
            let normalized = raw.replacingOccurrences(of: "：", with: ":")
            let parts = normalized.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let targetPart = String(parts[0])
            let numStr = targetPart.replacingOccurrences(of: ",", with: "")
                .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
                .joined()
            if var value = Double(numStr), value > 0 {
                if targetPart.contains("万") {
                    value *= 10_000
                } else if targetPart.contains("千") {
                    value *= 1_000
                }
                let reward = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !reward.isEmpty {
                    tiers.append(CampaignTier(targetValue: value, rewardDescription: reward))
                }
            }
        }
        return tiers.sorted { $0.targetValue < $1.targetValue }
    }

    /// Bounds a target value safely before rounding to `Int64` so malformed OCR numbers never trap.
    private static func safeTargetKey(_ value: Double) -> Int64? {
        guard value.isFinite, value > 0, value <= 1_000_000_000 else { return nil }
        return Int64(value.rounded())
    }

    /// Deterministically extracts explicit multi-tier threshold->reward clauses from source text
    /// (e.g., "满5000元赠20元刷卡金，满20000元赠88元刷卡金" or "满1万元赠30元刷卡金、满2万元赠88元刷卡金"),
    /// protecting against small-model `万` unit drops or omitted/hallucinated tiers.
    /// Groups candidates by normalized unit (`cny`, `usd`, `count`) and returns a non-empty array
    /// only when at least 2 distinct tiers of the SAME unit are explicitly present.
    public static func extractDeterministicCampaignTiers(from text: String) -> [CampaignTier] {
        guard !text.isEmpty,
              let regex = try? NSRegularExpression(
                  pattern: #"(累计|单笔)?(?:消费|刷卡|支付|乘机|实飞|飞行|飞|定级)?\s*(?:满|达)\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?\s*(元|人民币|RMB|CNY|美元|USD|个?航段|笔|次|公里|定级里程|里程|积分|积点)\s*(?:即可|可)?\s*(?:获赠|赠送|赠|送|返现|返|享|领|领取|得|立减|奖励)\s*([^\n，,。；;、/或]{2,28}?)(?=(?:[，,。；;、/\s]|或|(?:累计|单笔)?(?:消费|刷卡|支付|乘机|实飞|飞行|飞|定级)?(?:满|达)|$))"#,
                  options: [.caseInsensitive]
              ) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        struct RawTierMatch {
            let scope: String
            let unit: ProgressUnit
            let key: Int64
            let tier: CampaignTier
        }
        var rawMatches: [RawTierMatch] = []
        for match in regex.matches(in: text, range: nsRange) {
            guard let numRange = Range(match.range(at: 2), in: text),
                  let unitRange = Range(match.range(at: 4), in: text),
                  let rewardRange = Range(match.range(at: 5), in: text) else { continue }
            let rawNum = String(text[numRange]).replacingOccurrences(of: ",", with: "")
            guard var val = Double(rawNum), val.isFinite, val > 0 else { continue }
            if match.range(at: 3).location != NSNotFound,
               let multRange = Range(match.range(at: 3), in: text) {
                let mult = String(text[multRange])
                if mult == "万" {
                    val *= 10_000
                } else if mult == "千" {
                    val *= 1_000
                }
            }
            guard let key = safeTargetKey(val) else { continue }
            let unitStr = String(text[unitRange]).lowercased()
            let normalizedUnit: ProgressUnit = {
                if unitStr.contains("usd") || unitStr.contains("美元") { return .usd }
                if unitStr == "笔" || unitStr == "次" || unitStr.contains("航段") { return .count }
                if unitStr.contains("里程") || unitStr.contains("公里") || unitStr.contains("积分") || unitStr.contains("积点") { return .points }
                return .cny
            }()
            let scope: String = (match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: text).map { String(text[$0]) }
                : nil) ?? ""
            let reward = String(text[rewardRange])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "！!。，,；;、/")))
            guard !reward.isEmpty else { continue }
            rawMatches.append(RawTierMatch(
                scope: scope,
                unit: normalizedUnit,
                key: key,
                tier: CampaignTier(targetValue: val, rewardDescription: reward)
            ))
        }

        // Group by unit and pick the strongest single-unit bucket with >= 2 distinct thresholds.
        // If a unit mixes "单笔" (per-transaction qualifier) with "累计"/unscoped cumulative tiers, drop "单笔".
        let grouped = Dictionary(grouping: rawMatches, by: \.unit)
        var bestTiers: [CampaignTier] = []
        for (_, items) in grouped {
            let hasCumulativeOrUnscoped = items.contains { $0.scope != "单笔" }
            let filtered = hasCumulativeOrUnscoped ? items.filter { $0.scope != "单笔" } : items
            var byTarget: [Int64: CampaignTier] = [:]
            for item in filtered {
                if let existing = byTarget[item.key] {
                    if item.tier.rewardDescription.count > existing.rewardDescription.count {
                        byTarget[item.key] = item.tier
                    }
                } else {
                    byTarget[item.key] = item.tier
                }
            }
            if byTarget.count >= 2 && byTarget.count > bestTiers.count {
                bestTiers = byTarget.values.sorted { $0.targetValue < $1.targetValue }
            }
        }
        return bestTiers
    }

    public static func isPlaceholderURL(_ raw: String) -> Bool {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let placeholderHosts = ["example.com", "example.org", "example.net", "your-link.com", "placeholder.com", "xxx.com"]
        return placeholderHosts.contains { low.contains($0) }
    }

    /// Delegates to the single canonical deterministic passphrase extractor in `GroundedMessageFacts`.
    public static func extractExplicitPassphrases(from text: String) -> [String] {
        GroundedMessageFacts.extractExplicitPassphrases(from: text)
    }

    /// Rejects OCR brand logo phrases (e.g., "BAXK OF CHEXA") and plain Chinese discount prose (e.g., "返20元")
    /// while preserving legitimate symbol-wrapped passphrases (`#...#`) and Chinese passphrases backed by
    /// explicit `口令`/`暗号` context in the source text.
    public static func isLikelyBrandOrNoiseCode(
        _ code: String,
        sourceText: String = "",
        knownExplicitPassphrases: Set<String>? = nil
    ) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPassphraseSymbol = trimmed.contains("#") || trimmed.contains("￥") || trimmed.contains("¥")
        if hasPassphraseSymbol {
            return false
        }
        let hasChinese = trimmed.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        if hasChinese {
            // Preserve genuine Chinese passphrases explicitly introduced by a passphrase cue in the source text.
            let isExplicitPassphrase: Bool
            if let knownExplicitPassphrases {
                isExplicitPassphrase = knownExplicitPassphrases.contains(trimmed.lowercased())
            } else {
                isExplicitPassphrase = !sourceText.isEmpty
                    && GroundedMessageFacts.extractExplicitPassphrases(from: sourceText)
                        .contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
            }
            if isExplicitPassphrase {
                return false
            }
            // Otherwise reject plain Chinese benefit phrases like "返20元" or "立减5元".
            return true
        }
        // Reject bare short numeric tokens (< 6 digits like "5", "88", "2026", "8848") that represent
        // amounts, years, or card last-4 rather than real redemption codes.
        if trimmed.count < 6 && trimmed.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            return true
        }
        if trimmed.contains(" ") {
            let hasDigit = trimmed.rangeOfCharacter(from: .decimalDigits) != nil
            if !hasDigit {
                let stripped = trimmed.replacingOccurrences(of: " ", with: "")
                let asciiLetters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
                if !stripped.isEmpty && stripped.unicodeScalars.allSatisfy({ asciiLetters.contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    /// Strips message publish timestamps (e.g. `消息发布时间：2026/08/10 20:10`) so undated offers never
    /// inherit their publish timestamp as a fake expiration date.
    public static func strippingPublishTimestamps(from text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:消息)?发布时间[：:]\s*\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2}(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?"#
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// Checks whether source text actually states a deadline or active month (not merely a bare message header
    /// publish timestamp like "2026/12/10 20:10" or phone status-bar clock "20:47").
    public static func containsExplicitDeadlineOrMonthCue(in text: String) -> Bool {
        let cleaned = strippingPublishTimestamps(from: text)
        let pattern = #"(\d{1,2}[-~至到]\d{1,2}月|\d{1,2}月\d{1,2}[日号]|(至|到|截止|[-~])\s*\d{1,2}\.\d{1,2}|\d{4}\.\d{1,2}\.\d{1,2}|(?:by|before|until|through|valid\s+through|expires?)\s*\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2}|[（(]\d{1,2}月[）)]|(?<!每)\d{1,2}月(底|份|内|通过|消费|活动|截止|有效|前)|有效期|截止|前[可领下兑报名]|内有效|本月|月底|今日|今晚|明天|明日|周[一二三四五六日天]|星期[一二三四五六日天]|\d+天内|\d+小时内)"#
        return cleaned.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Checks whether the raw source text actually mentions a date, deadline, or relative time cue,
    /// preventing small on-device models from echoing the anchor timestamp as a fake expiration date.
    public static func containsExplicitTimeExpression(in text: String) -> Bool {
        let cleaned = strippingPublishTimestamps(from: text)
        let pattern = #"(\d{4}[-/\.年]\d{1,2}|\d{1,2}[-~至到]\d{1,2}月|\d{1,2}月\d{1,2}[日号]|(至|到|截止|[-~])\s*\d{1,2}\.\d{1,2}|(?<!每)\d{1,2}月(底|份|内|通过|消费|活动|截止|有效|前)|有效期为?\d{1,2}月|\d{1,2}:\d{2}|今天|今日|今晚|明天|明日|明晚|后天|本周|本周末|本月|月底|下周|下月|周[一二三四五六日天]|星期[一二三四五六日天]|截止|有效期|有效|前[可领下兑]|内有效|\d+天内|\d+小时内)"#
        return cleaned.range(of: pattern, options: .regularExpression) != nil
    }

    /// Parses date strings with strict Gregorian calendar validation (no silent rollover on e.g. `2026-02-30`)
    /// and role-aware default time-of-day (`00:00:00` for `.start`, `23:59:00` for `.expire`).
    public static func parseDateString(_ raw: String, role: DateParseRole = .expire) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) { return date }

        let pattern = #"^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
              let yR = Range(match.range(at: 1), in: trimmed),
              let mR = Range(match.range(at: 2), in: trimmed),
              let dR = Range(match.range(at: 3), in: trimmed),
              let year = Int(trimmed[yR]),
              let month = Int(trimmed[mR]),
              let day = Int(trimmed[dR]) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = TimeZone.current
        comps.year = year
        comps.month = month
        comps.day = day

        if match.range(at: 4).location != NSNotFound,
           let hR = Range(match.range(at: 4), in: trimmed),
           let minR = Range(match.range(at: 5), in: trimmed),
           let hour = Int(trimmed[hR]),
           let minute = Int(trimmed[minR]) {
            comps.hour = hour
            comps.minute = minute
            if match.range(at: 6).location != NSNotFound,
               let sR = Range(match.range(at: 6), in: trimmed),
               let second = Int(trimmed[sR]) {
                comps.second = second
            } else {
                comps.second = 0
            }
        } else {
            switch role {
            case .start:
                comps.hour = 0
                comps.minute = 0
                comps.second = 0
            case .expire:
                comps.hour = 23
                comps.minute = 59
                comps.second = 0
            }
        }

        guard comps.isValidDate(in: calendar) else {
            return nil
        }
        return calendar.date(from: comps)
    }

    /// Corrects small-model institution hallucinations (e.g., `95559` + `【交通银行】` emitted as `中国农业银行`)
    /// when deterministic shortcode/signature grounding identifies a known institution and the model's emitted
    /// institution does not appear in the message text at all.
    public static func groundedCanonicalIssuer(
        hints: MessageGroundingHints,
        sourceWithSender: String,
        currentIssuer: String,
        currentDomain: DealDomain
    ) -> (issuerName: String, domain: DealDomain)? {
        // Resolve the strongest deterministic institution candidate.
        // Shared carrier gateway `95516` serves both `中国银联` (card network) and `云闪付` (payment platform),
        // so an explicit `【云闪付】` bracket signature takes precedence over `95516`.
        let candidate: (issuerName: String, domain: DealDomain)? = {
            let bracketCandidate: (issuerName: String, domain: DealDomain)? = {
                for sig in hints.bracketSignatures {
                    if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: sig) {
                        return (known.canonicalName, known.domain)
                    }
                }
                return nil
            }()
            if let senderIssuer = hints.senderIssuer {
                if senderIssuer.canonicalName == "中国银联",
                   let bracket = bracketCandidate,
                   bracket.issuerName == "云闪付" {
                    return bracket
                }
                return (senderIssuer.canonicalName, senderIssuer.domain)
            }
            return bracketCandidate
        }()

        guard let grounded = candidate, grounded.issuerName != currentIssuer else {
            return nil
        }

        // Special case: if `95516` caused the model to emit `中国银联` while the explicit bracket signature is `【云闪付】`,
        // override deterministically with `云闪付`.
        if grounded.issuerName == "云闪付" && currentIssuer == "中国银联" {
            return grounded
        }

        // If the model's emitted issuer actually appears in the message (e.g., co-branded or partner-delivered perk),
        // trust the model's attribution. Otherwise, override with the deterministic grounded institution.
        let loweredSource = sourceWithSender.lowercased()
        let currentEntry = IssuerRegistry.allIssuers.first(where: { $0.canonicalName == currentIssuer })
        let currentAliases = ([currentIssuer] + (currentEntry?.aliases ?? [])).filter { $0.count >= 2 }
        let currentMentioned = currentAliases.contains { loweredSource.contains($0.lowercased()) }
        return currentMentioned ? nil : grounded
    }

    /// Extracts an explicit numeric campaign target from source text when small on-device models omit
    /// `targetValue` or under-report the top tier of a multi-tier spend campaign.
    public static func extractDeterministicCampaignTarget(
        from text: String
    ) -> (unit: ProgressUnit, targetValue: Double, isMultiTierMax: Bool)? {
        // Strip participation-limit phrases like "每人限参与1次" so caps never masquerade as count targets.
        let cleanedText: String = {
            guard let capRegex = try? NSRegularExpression(
                pattern: #"(?:每人|每位|每户|每卡|活动期间|每[周月日])?限(?:参与|领|领取|享|兑|兑换|购|用|获赠)\s*\d+\s*[次笔份张]"#
            ) else {
                return text
            }
            let r = NSRange(text.startIndex..<text.endIndex, in: text)
            return capRegex.stringByReplacingMatches(in: text, range: r, withTemplate: "")
        }()
        let nsRange = NSRange(cleanedText.startIndex..<cleanedText.endIndex, in: cleanedText)

        // 1. Explicit transaction/flight/check-in count target (supports multi-tier flight challenges like "飞满2航段...飞满4航段...飞满6航段").
        if let countRegex = try? NSRegularExpression(
            pattern: #"(?:累计|支付|消费|刷卡|交易|乘坐|搭乘|实飞|飞行|飞|打卡|签到|达标|满|达)\s*(?:满|达)?\s*(\d{1,3})\s*(?:笔|次|个?航段)"#
        ) {
            var countVals: [Double] = []
            for match in countRegex.matches(in: cleanedText, range: nsRange) {
                if let numRange = Range(match.range(at: 1), in: cleanedText),
                   let val = Double(cleanedText[numRange]), val > 0 {
                    countVals.append(val)
                }
            }
            if let maxCount = countVals.max() {
                return (.count, maxCount, Set(countVals).count >= 2)
            }
        }

        // 1b. Explicit mileage/points accumulation target (supports multi-tier & 万/千 multipliers, e.g., "累计满5000定级里程...满1万里程").
        if let milesRegex = try? NSRegularExpression(
            pattern: #"(?:刷卡|消费|乘机|飞行|定级)?(?:累计|满|达)\s*(?:满|达)?\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?\s*(?:公里|定级里程|消费里程|里程|积分|积点)"#
        ) {
            var mileVals: [Double] = []
            for match in milesRegex.matches(in: cleanedText, range: nsRange) {
                guard let numRange = Range(match.range(at: 1), in: cleanedText) else { continue }
                let rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                guard var val = Double(rawNum), val > 0 else { continue }
                if match.range(at: 2).location != NSNotFound,
                   let multRange = Range(match.range(at: 2), in: cleanedText) {
                    let mult = String(cleanedText[multRange])
                    if mult == "万" { val *= 10_000 }
                    else if mult == "千" { val *= 1_000 }
                }
                mileVals.append(val)
            }
            if let maxMiles = mileVals.max() {
                return (.points, maxMiles, Set(mileVals).count >= 2)
            }
        }

        // 2. Explicit spend-amount thresholds (e.g., "满5000元赠20元...满20000元赠88元", "spend $500 USD").
        if let spendRegex = try? NSRegularExpression(
            pattern: #"(?:累计|单笔)?(?:消费|刷卡|支付)?\s*(?:满|达)\s*(\d[\d,]*(?:\.\d+)?)\s*(万)?\s*(元|人民币|RMB|CNY|美元|USD)"#,
            options: [.caseInsensitive]
        ) {
            var cnyValues: [Double] = []
            var usdValues: [Double] = []
            for match in spendRegex.matches(in: cleanedText, range: nsRange) {
                guard let numRange = Range(match.range(at: 1), in: cleanedText),
                      let unitRange = Range(match.range(at: 3), in: cleanedText) else { continue }
                let rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                guard var val = Double(rawNum), val > 0 else { continue }
                if match.range(at: 2).location != NSNotFound {
                    val *= 10_000
                }
                let unitStr = String(cleanedText[unitRange]).lowercased()
                if unitStr.contains("usd") || unitStr.contains("美元") {
                    usdValues.append(val)
                } else {
                    cnyValues.append(val)
                }
            }
            if let maxUSD = usdValues.max() {
                return (.usd, maxUSD, usdValues.count >= 2)
            }
            if let maxCNY = cnyValues.max() {
                return (.cny, maxCNY, cnyValues.count >= 2)
            }
        }

        // 2b. English spend-amount thresholds (e.g., "spend $800 USD", "spend 800 USD", "spend ¥3,000").
        // Word boundary `\b` prevents matching "surcharge $50" or "recharge $20".
        if let engSpendRegex = try? NSRegularExpression(
            pattern: #"\b(?:spend|purchase|charge)\s+(?:at\s+least\s+)?(?:(\$|USD\s*|US\$\s*|¥|CNY\s*|RMB\s*)(\d[\d,]*(?:\.\d+)?)(?:\s*(USD|CNY|RMB))?|(\d[\d,]*(?:\.\d+)?)\s*(USD|CNY|RMB)\b)"#,
            options: [.caseInsensitive]
        ) {
            var usdValues: [Double] = []
            var cnyValues: [Double] = []
            for match in engSpendRegex.matches(in: cleanedText, range: nsRange) {
                let rawNum: String
                let currHint: String
                if match.range(at: 2).location != NSNotFound,
                   let currRange = Range(match.range(at: 1), in: cleanedText),
                   let numRange = Range(match.range(at: 2), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    let prefix = String(cleanedText[currRange]).lowercased()
                    let suffix = (match.range(at: 3).location != NSNotFound
                        ? Range(match.range(at: 3), in: cleanedText).map { String(cleanedText[$0]).lowercased() }
                        : nil) ?? ""
                    currHint = "\(prefix) \(suffix)"
                } else if match.range(at: 4).location != NSNotFound,
                          let numRange = Range(match.range(at: 4), in: cleanedText),
                          let suffixRange = Range(match.range(at: 5), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    currHint = String(cleanedText[suffixRange]).lowercased()
                } else {
                    continue
                }
                guard let val = Double(rawNum), val.isFinite, val > 0, val <= 1_000_000_000 else { continue }
                if currHint.contains("¥") || currHint.contains("cny") || currHint.contains("rmb") {
                    cnyValues.append(val)
                } else {
                    usdValues.append(val)
                }
            }
            if let maxUSD = usdValues.max() {
                return (.usd, maxUSD, usdValues.count >= 2)
            }
            if let maxCNY = cnyValues.max() {
                return (.cny, maxCNY, cnyValues.count >= 2)
            }
        }

        return nil
    }

    /// Corrects card-network issuer hallucinations (e.g., an English "Visa" offer emitted as "美国运通")
    /// when the current issuer does not appear anywhere in sender/text/OCR while another card network does.
    /// Canonical names match `IssuerRegistry.allIssuers` (`"万事达"`, `"Visa"`, `"美国运通"`, `"JCB"`, `"中国银联"`).
    public static func groundedCardNetworkIssuer(in sourceWithSender: String, currentIssuer: String) -> String? {
        let lowered = sourceWithSender.lowercased()
        let networks: [(canonical: String, cues: [String])] = [
            ("Visa", ["visa", "维萨"]),
            ("万事达", ["mastercard", "万事达"]),
            ("美国运通", ["american express", "amex", "运通"]),
            ("JCB", ["jcb"]),
            ("中国银联", ["unionpay", "银联"])
        ]
        if let current = networks.first(where: { $0.canonical == currentIssuer }) {
            let currentMentioned = current.cues.contains { lowered.contains($0) }
            if currentMentioned {
                return nil
            }
        }
        let matched = networks.filter { net in
            net.cues.contains { lowered.contains($0) }
        }
        return matched.count == 1 ? matched[0].canonical : nil
    }

    /// Requires concrete campaign-achievement wording before allowing `isCompletionNotice = true`,
    /// preventing ordinary voucher issuance or birthday perks from auto-completing unrelated active campaigns.
    public static func hasExplicitCompletionNoticeCue(in text: String) -> Bool {
        let pattern = #"(已达标|达标档位|活动达标|达标奖励|消费达标.*(获|送|领|得)|完成目标|已完成(活动|任务|挑战)|达成[^\n]{0,8}(目标|档位|任务|条件)|恭喜您[^\n]{0,20}(达标|完成|达成)|挑战成功|milestone reached|goal reached|achieved.*tier)"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Deterministically extracts an explicit calendar deadline (`yyyy年M月d日` / `yyyy-MM-dd` / `yyyy.MM.dd`)
    /// or explicit same-day relative deadline (`今晚`/`今日` anchored to `anchorDate`), prioritizing validity/expiry
    /// cues over earlier enrollment-only deadlines and validating dates strictly against the Gregorian calendar.
    public static func extractExplicitDeadlineDate(from text: String, anchorDate: Date? = nil) -> Date? {
        let cleaned = strippingPublishTimestamps(from: text)
        let patterns: [(regex: String, yGroup: Int, mGroup: Int, dGroup: Int, priority: Int)] = [
            // Highest priority (3): explicit validity/expiry prefix cues
            (#"(?:有效期至|有效至|截止至|截至|截止日期[：:]?|活动[^\n]{0,8}至|消费有效期至)\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]"#, 1, 2, 3, 3),
            (#"(?:valid\s+through|expires?|有效期至|有效至|截止至|截至)\s*(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})"#, 1, 2, 3, 3),
            // Medium priority (2): general range end / English deadline cues
            (#"(?:by|before|until|through|至)\s*(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})"#, 1, 2, 3, 2),
            (#"(?:至)\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]"#, 1, 2, 3, 2),
            // Standard priority (2, downgraded to 1 if immediately followed by 报名/登记): date-before-suffix cues
            (#"(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]\s*(?:前|之前|截止|有效|前有效|前可)"#, 1, 2, 3, 2),
            (#"(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})\s*(?:前|之前|截止|有效)"#, 1, 2, 3, 2)
        ]

        let nsRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current

        struct Candidate {
            let date: Date
            let priority: Int
            let location: Int
        }
        var candidates: [Candidate] = []

        for spec in patterns {
            guard let regex = try? NSRegularExpression(pattern: spec.regex, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: cleaned, range: nsRange) {
                guard let yr = Range(match.range(at: spec.yGroup), in: cleaned),
                      let mr = Range(match.range(at: spec.mGroup), in: cleaned),
                      let dr = Range(match.range(at: spec.dGroup), in: cleaned),
                      let year = Int(cleaned[yr]),
                      let month = Int(cleaned[mr]),
                      let day = Int(cleaned[dr]) else { continue }

                var comps = DateComponents()
                comps.calendar = calendar
                comps.timeZone = TimeZone.current
                comps.year = year
                comps.month = month
                comps.day = day
                comps.hour = 23
                comps.minute = 59
                comps.second = 0
                guard comps.isValidDate(in: calendar), let date = calendar.date(from: comps) else { continue }

                // Downgrade enrollment-only deadlines (e.g. "2026年8月15日前完成报名") when an activity expiry also exists.
                var effectivePriority = spec.priority
                if let matchRange = Range(match.range, in: cleaned) {
                    let afterStart = matchRange.upperBound
                    let afterEnd = cleaned.index(afterStart, offsetBy: min(8, cleaned.distance(from: afterStart, to: cleaned.endIndex)))
                    let trailing = String(cleaned[afterStart..<afterEnd])
                    if trailing.contains("报名") || trailing.contains("登记") {
                        effectivePriority = 1
                    }
                }
                candidates.append(Candidate(date: date, priority: effectivePriority, location: match.range.location))
            }
        }

        if let best = candidates.max(by: { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            if a.date != b.date { return a.date < b.date }
            return a.location < b.location
        }) {
            return best.date
        }

        // Deterministic same-day anchor for explicit "今晚 / 今日23:59前" cues when no explicit calendar date appears.
        if let anchorDate,
           cleaned.range(of: #"(今晚|今日\s*2[0-4][:：]|今日前|当天有效|当日有效)"#, options: .regularExpression) != nil {
            return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: anchorDate)
        }

        return nil
    }
}
