import DealRadarCore
import Foundation

/// Zero-cost conservative pre-filter across WeChat group chats (`wx_group`), personal SMS (`messages`),
/// and official account notices (`wx_official`), plus high-precision personal-receipt gate bypasses.
public enum TrivialGroupNoiseFilter {
    public static let maxShortChitChatCharacters = 15
    public static let maxQuotedTrivialReplyCharacters = 20
    public static let maxNumberlessChitChatCharacters = 60

    private static let placeholderTokenRegex = try! NSRegularExpression(
        pattern: #"\[[^\[\]\r\n]{1,10}\]"#,
        options: []
    )

    private static let signalKeywords: [String] = [
        "http://", "https://", "www.", ".com", ".cn",
        "¥", "￥", "$", "%",
        "元", "块", "券", "减", "返", "折", "免", "送", "领", "抢",
        "报", "名", "达标", "到账", "入账", "积分", "里程", "立减",
        "红包", "刷卡", "返现", "羊毛", "名额", "贵宾", "龙腾", "机场",
        "航司", "酒店", "白金", "信用卡", "借记卡", "银联", "云闪付",
        "支付宝", "微信支付",
        "招行", "工行", "建行", "农行", "中行", "交行", "广发", "中信",
        "浦发", "民生", "兴业", "平安", "光大", "华夏", "邮储", "汇丰",
        "花旗", "运通", "万事达", "visa", "amex", "master",
        "jd", "京东", "美团", "淘宝", "饿了么", "携程", "飞猪",
        "星巴克", "瑞幸", "麦当劳", "肯德基", "加油", "中石化", "中石油",
        "盒马", "山姆", "开市客", "话费", "电费", "水电",
        "满", "抽", "换", "兑", "续", "凉", "黄", "黑",
        "翻车", "实测", "肉测", "亲测", "已领", "已到", "已撸",
        "上车", "下车", "bug", "毛", "水",
    ]

    private static let quotedNewOfferKeywords: [String] = [
        "http://", "https://", "www.",
        "满", "减", "返", "送", "折", "元", "块",
        "立减", "刷卡金", "券", "积分", "里程", "报名",
        "开卡", "首刷", "新户", "达标", "抢",
    ]

    private static let numberOrConcreteDealRegex = try! NSRegularExpression(
        pattern: #"[0-9一二两三四五六七八九十百千万]|https?://|www\.|无门槛|半价|免单|免费|立减|满减|返现|多倍积分|双倍积分|首刷|开卡礼|新户礼|免年费|贵宾厅"#,
        options: [.caseInsensitive]
    )

    private static let systemNoticeMarkers: [String] = [
        "拍了拍", "加入了群聊", "邀请你加入群聊", "撤回了一条消息",
        "修改群名为", "移出了群聊", "开启了群聊邀请确认", "收到红包，请在手机上查看",
    ]

    private static let shakeDealMarkers: [String] = [
        "摇一摇", "摇优惠",
    ]

    private static let referralSpamMarkers: [String] = [
        "砍一刀", "帮我点", "助力一下", "拼多多助力", "求助力", "互助一下",
    ]

    private static let secondhandTradeMarkers: [String] = [
        "低价出", "出个", "收个", "代拍", "代订", "闲鱼",
    ]

    private static let nonFinancialURLHosts: [String] = [
        "https://github.com", "http://github.com",
        "https://x.com", "https://twitter.com",
        "https://bilibili.com", "https://www.bilibili.com", "https://b23.tv",
        "https://youtube.com", "https://www.youtube.com", "https://youtu.be",
        "https://www.zhihu.com", "https://zhihu.com",
    ]

    private static let routineBankSMSMarkers: [String] = [
        "消费人民币", "银联扣款", "转入人民币", "转出人民币",
        "剩余应还款", "账单已出", "还款成功", "自动还款", "最后还款日",
        "临额调整", "临时额度", "发起退款", "退款人民币",
        "分期还款", "账单分期", "现金分期",
        "防骚扰服务提醒", "外卖已放",
        "到期还款日", "账单人民币应还款额", "当期本息金额", "归还本金",
    ]

    private static let mileageExpiryMarkers: [String] = [
        "到期", "过期", "作废", "清零", "即将失效",
    ]

    private static let cloudOpsAlertMarkers: [String] = [
        "CM alarm", "Tencent Cloud", "【腾讯云】", "【Tencent】", "【Trovo】",
    ]

    private static let otpSMSRegex = try! NSRegularExpression(
        pattern: #"验证码|动态码|校验码|动态密码|确认码|授权码|OTP|PIN is:|verification code"#,
        options: [.caseInsensitive]
    )

    private static let parcelSMSRegex = try! NSRegularExpression(
        pattern: #"取件码|菜鸟驿站|多多驿站|丰巢|快递已|包裹已|已放入.{0,8}柜|凭.{1,16}取.{0,8}包裹"#
    )

    private static let extendedRoutineBankSMSRegex = try! NSRegularExpression(
        pattern: #"消费\d+(?:\.\d+)?元|支出\d+(?:\.\d+)?元|存入\d+(?:\.\d+)?元|支付了(?:CNY|HKD|USD)|当前可用额度|可用额度\d|已开通.{0,12}快捷支付"#
    )

    private static let investmentFundSMSRegex = try! NSRegularExpression(
        pattern: #"【中信证券】|【蚂蚁基金】|分红方式|基金.{0,8}净值|申购确认|赎回确认|国债逆回购|投资有风险"#
    )

    private static let carrierNoticeSMSRegex = try! NSRegularExpression(
        pattern: #"【公益短信】|流量提醒|降速提醒|话费余额|套餐余量|国际漫游|反诈宣传"#
    )

    private static let financialContextKeywords: [String] = [
        "银行", "信用卡", "借记卡", "储蓄卡", "银联", "云闪付", "立减金", "刷卡金", "运通",
    ]

    private static let smsBenefitGuardKeywords: [String] = [
        "达标", "立减", "返现", "奖励", "礼遇", "兑换", "优惠券",
        "权益", "红包", "免单", "积分", "赠送", "中奖", "领取",
        "报名", "核销", "代金券", "满减", "立返", "刷卡金", "返还",
        "抽奖", "免息券", "加赠", "首刷", "开卡礼", "新户礼", "新客礼",
        "里程", "到期", "券码", "消费券", "卡券", "获赠", "发放",
        "到账", "累计", "还差", "进度", "扣减", "贵宾厅", "龙腾",
        "接送机", "剩余", "E卡", "年费", "礼券", "立返金",
    ]

    private static let lowercaseECardRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])e卡"#
    )

    /// Routine repayment / statement / credit-limit phrases whose embedded substrings
    /// (`里程`, `到期`, `剩余`) do not signify a card benefit, expiry alert, or reward receipt.
    private static let routineNonBenefitCompoundPhrases: [String] = [
        "里程账单已出炉",
        "到期还款日",
        "到期还款",
        "剩余应还款",
        "剩余应还",
        "剩余可用额度",
        "剩余额度",
        "剩余本金",
    ]

    private static func hasSMSBenefitGuard(in text: String) -> Bool {
        var scrubbed = text
        for phrase in routineNonBenefitCompoundPhrases where scrubbed.contains(phrase) {
            scrubbed = scrubbed.replacingOccurrences(of: phrase, with: "")
        }
        if smsBenefitGuardKeywords.contains(where: { scrubbed.contains($0) }) {
            return true
        }
        let range = NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed)
        return lowercaseECardRegex.firstMatch(in: scrubbed, range: range) != nil
    }

    private static let deterministicFactPassRegex = try! NSRegularExpression(
        pattern: #"刷卡金转入|刷卡金返还|刷卡金撤销|返现撤销|返现扣回|返现退回|刷卡金退回|刷卡金扣回|立返金撤销|您已达标|您本月已达标|已满足.{0,24}达标条件|已报名成功|报名成功|立减金.{0,16}券码|券码为[A-Za-z0-9]{6,}|可获得.{0,8}返现"#
    )

    private static let deterministicFactExclusionMarkers: [String] = [
        "现金借款", "闪电贷", "圆梦金", "白金卡升级资格", "升级白金卡", "可提额度", "账单分期", "现金分期",
    ]

    /// Unified zero-AI pre-filter entry across WeChat groups, SMS, and official accounts.
    public static func shouldSkipZeroAI(_ source: SourceRecord) -> Bool {
        shouldSkip(source) || shouldSkipRoutineBankSMS(source) || shouldSkipRoutineOfficialNotice(source)
    }

    /// High-precision deterministic bypass for personal bank receipt SMS (e.g. ABC `刷卡金转入`,
    /// explicit enrollment/milestone confirmations) so batch-gate attention drops never miss personal receipts.
    public static func shouldForceFactGatePass(_ source: SourceRecord) -> Bool {
        guard source.kind == .messages else { return false }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard financialContextKeywords.contains(where: { text.contains($0) }) else { return false }
        guard !deterministicFactExclusionMarkers.contains(where: { text.contains($0) }) else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return deterministicFactPassRegex.firstMatch(in: text, range: range) != nil
    }

    /// Conservative zero-AI bypass for routine official-account bank transaction notifications
    /// (e.g. CCB `[链接] 交易结果通知`) containing zero reward/offer/milestone signals.
    public static func shouldSkipRoutineOfficialNotice(_ source: SourceRecord) -> Bool {
        guard source.kind == .wxOfficial else { return false }
        guard source.assetHashes.isEmpty, source.attachmentRetryAttempts == 0 else { return false }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let isTxnNotice = text.contains("交易结果通知")
            || (text.contains("交易金额：") && text.contains("可用额度："))
        guard isTxnNotice else { return false }
        return !hasSMSBenefitGuard(in: text)
    }

    /// Conservative zero-AI bypass for cloud ops alerts, OTPs, parcel pickup codes, routine bank transaction/bill
    /// alerts, brokerage/fund notices, and carrier alerts containing zero reward/offer/milestone signals.
    public static func shouldSkipRoutineBankSMS(_ source: SourceRecord) -> Bool {
        if shouldForceFactGatePass(source) {
            return false
        }
        guard source.kind == .messages else { return false }
        guard source.assetHashes.isEmpty, source.attachmentRetryAttempts == 0 else { return false }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        // Cloud infrastructure / server ops alerts never contain personal card rewards.
        if cloudOpsAlertMarkers.contains(where: { text.contains($0) }) {
            return true
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)

        // Carrier notices without any bank/payment/card-reward context.
        if carrierNoticeSMSRegex.firstMatch(in: text, range: range) != nil,
           !financialContextKeywords.contains(where: { text.contains($0) }) {
            return true
        }

        if hasSMSBenefitGuard(in: text) {
            return false
        }

        // Skip routine monthly mileage statements only when they contain no expiring/forfeited mileage cue.
        if text.contains("里程账单已出炉") {
            return !mileageExpiryMarkers.contains(where: { text.contains($0) })
        }

        if routineBankSMSMarkers.contains(where: { text.contains($0) }) {
            return true
        }
        if otpSMSRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if parcelSMSRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if extendedRoutineBankSMSRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if investmentFundSMSRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        return false
    }

    public static func shouldSkip(_ source: SourceRecord) -> Bool {
        // Strictly scope to WeChat group chat; never pre-skip SMS, official accounts, posters, or manual imports.
        guard source.kind == .wxGroup else { return false }
        // Never skip messages carrying poster/image attachments or pending delayed attachments.
        guard source.assetHashes.isEmpty, source.attachmentRetryAttempts == 0 else { return false }

        // Rule H: Quoted reply whose own new reply text is trivial (<= 20 chars, zero digits/URLs/new-offer signals).
        // The quoted parent message is already captured and scanned as its own source in the group stream.
        if source.evidenceBlocks.contains(where: \.quoted) {
            let replyText = source.evidenceBlocks
                .filter { !$0.quoted }
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if replyText.isEmpty || isPlaceholderOrEmojiOnly(replyText) {
                return true
            }
            if replyText.count <= maxQuotedTrivialReplyCharacters,
               !replyText.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
                let loweredReply = replyText.lowercased()
                if !quotedNewOfferKeywords.contains(where: { loweredReply.contains($0) }) {
                    return true
                }
            }
        }

        let combined: String = {
            var parts: [String] = []
            let raw = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { parts.append(raw) }
            for block in source.evidenceBlocks {
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && !raw.contains(text) {
                    parts.append(text)
                }
            }
            return parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        // Rule A: empty text or solely WeChat bracket placeholders (`[表情]`, `[语音]`, ...), emoji, whitespace & punctuation.
        if combined.isEmpty || isPlaceholderOrEmojiOnly(combined) {
            return true
        }

        let lowered = combined.lowercased()

        // Rule C: WeChat system notices (join/poke/recall/group rename).
        if combined.count <= 120, systemNoticeMarkers.contains(where: { combined.contains($0) }) {
            return true
        }

        // Rule D: WeChat Shake-for-Deals (摇优惠 / 摇一摇) text chatter.
        if shakeDealMarkers.contains(where: { combined.contains($0) }) {
            return true
        }

        // Rule E: Pinduoduo / mutual-help referral spam.
        if referralSpamMarkers.contains(where: { combined.contains($0) }) {
            return true
        }

        // Rule F: Short personal secondhand / proxy-buy trading messages (not official bank campaign rules).
        if combined.count <= 80,
           secondhandTradeMarkers.contains(where: { combined.contains($0) }),
           !combined.contains("报名"), !combined.contains("达标"), !combined.contains("官方") {
            return true
        }

        // Rule G: Bare non-financial social/dev URLs with no accompanying promo text.
        if !lowered.contains(where: { $0.isWhitespace }),
           nonFinancialURLHosts.contains(where: { lowered.hasPrefix($0) }) {
            return true
        }

        let combinedRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        let hasNumberOrConcreteDeal = numberOrConcreteDealRegex.firstMatch(in: combined, range: combinedRange) != nil

        // Rule I: Pure WeChat Channels (`[视频号]`) shares with no numeric or concrete deal signals.
        if combined.hasPrefix("[视频号]"), !hasNumberOrConcreteDeal {
            return true
        }

        // Rule B1: ultra-short chit-chat (`<= 15` characters) with zero digits, URLs, or offer/benefit signals.
        if combined.count <= maxShortChitChatCharacters {
            return !containsDigitOrSignal(combined)
        }

        // Rule B2: medium chit-chat (`16...60` characters) containing zero Arabic/Chinese numerals, URLs,
        // or concrete deal markers.
        if combined.count <= maxNumberlessChitChatCharacters, !hasNumberOrConcreteDeal {
            return true
        }

        return false
    }

    private static func isPlaceholderOrEmojiOnly(_ text: String) -> Bool {
        let stripped = placeholderTokenRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: ""
        )
        for scalar in stripped.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
                || scalar.properties.isEmoji
                || scalar.value == 0xFE0F
                || scalar.value == 0x200D {
                continue
            }
            return false
        }
        return true
    }

    private static func containsDigitOrSignal(_ text: String) -> Bool {
        if text.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
            return true
        }
        let lowered = text.lowercased()
        for kw in signalKeywords {
            if lowered.contains(kw) {
                return true
            }
        }
        return false
    }
}
