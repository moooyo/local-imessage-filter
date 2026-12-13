import Foundation

public enum OfferGuardPredicates {

    // MARK: - Deterministic Guardrail & Issuer Grounding Predicates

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

    /// Deterministically identifies pure bank/payment transaction alerts (spend, refund, balance, credit limit,
    /// repayment, bill notices) that carry ZERO deal, reward, discount, rebate, or campaign cues.
    /// Hybrid messages that append an offer/campaign footer (e.g. "消费500元...【活动】本月消费满3000返100元")
    /// or instant discount ("随机立减5元") always return `false` so real deals are never dropped.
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
        let manualClaimOrCodePattern = #"(?:(?:兑换码|券码|激活码)[^\n]{0,6}[A-Za-z0-9\-]{5,}|请(?:于|在)[^\n]{0,64}(?:领取|兑换)|请登录[^\n]{0,32}(?:领取|兑换)|点击[^\n]{0,64}领取)"#
        guard trimmed.range(of: manualClaimOrCodePattern, options: .regularExpression) != nil else {
            return false
        }

        // Must be grounded to a known target institution (either via official SMS shortcode or text mention).
        return IssuerRegistry.matchSenderShortcode(sender) != nil
            || IssuerRegistry.findFirstKnownIssuer(in: trimmed) != nil
    }

    /// Detects pure campaign-enrollment confirmation receipts (e.g. `您已成功报名12月消费达标活动，请按规则参与`)
    /// that contain zero progress numbers, zero redemption codes/links, and zero new reward terms.
    public static func isPureEnrollmentReceipt(in sourceText: String) -> Bool {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let receiptCue = #"(?:已成功报名|报名成功|已成功登记|登记成功|无需重复报名|无需再次登记)"#
        guard trimmed.range(of: receiptCue, options: .regularExpression) != nil else {
            return false
        }
        let actionableOrProgressCue = #"(?:https?://|兑换码|券码|已累计|已完成\s*\d+|还差\s*\d+|当前进度|已达标|满\s*\d+|立减\s*\d+|返\s*\d+)"#
        return trimmed.range(of: actionableOrProgressCue, options: [.regularExpression, .caseInsensitive]) == nil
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

    // MARK: - Action Entry Noise Filters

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
}
