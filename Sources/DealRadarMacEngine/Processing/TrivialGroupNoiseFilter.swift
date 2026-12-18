import DealRadarCore
import Foundation

/// Zero-cost conservative pre-filter for high-volume WeChat group chat (`wx_group`) sources.
/// Skips pure emoji/placeholder messages (e.g. `[表情]`, `[动画表情]`) and ultra-short chit-chat
/// (`<= 15` characters) containing zero digits, URLs, attachments, or offer/benefit/issuer signals
/// before invoking local `d3-flash-oQ4e` or remote extraction models.
public enum TrivialGroupNoiseFilter {
    public static let maxShortChitChatCharacters = 15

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
        "里程账单已出炉", "防骚扰服务提醒", "外卖已放",
    ]

    private static let smsBenefitGuardKeywords: [String] = [
        "达标", "立减", "返现", "奖励", "礼遇", "兑换", "优惠券",
        "权益", "红包", "免单", "积分", "赠送", "中奖", "领取",
        "报名", "核销", "代金券", "满减", "立返", "刷卡金", "返还",
        "抽奖", "免息券", "加赠", "首刷", "开卡礼", "新户礼", "新客礼",
    ]

    /// Conservative zero-AI bypass for routine SMS bank transaction alerts, monthly statements,
    /// repayments, temporary credit-limit notices, ordinary refunds, and paid installment promos
    /// that contain zero reward/offer/milestone signals.
    public static func shouldSkipRoutineBankSMS(_ source: SourceRecord) -> Bool {
        guard source.kind == .messages else { return false }
        guard source.assetHashes.isEmpty, source.attachmentRetryAttempts == 0 else { return false }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard routineBankSMSMarkers.contains(where: { text.contains($0) }) else { return false }
        return !smsBenefitGuardKeywords.contains(where: { text.contains($0) })
    }

    public static func shouldSkip(_ source: SourceRecord) -> Bool {
        // Strictly scope to WeChat group chat; never pre-skip SMS, official accounts, posters, or manual imports.
        guard source.kind == .wxGroup else { return false }
        // Never skip messages carrying poster/image attachments or pending delayed attachments.
        guard source.assetHashes.isEmpty, source.attachmentRetryAttempts == 0 else { return false }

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

        // Rule B: ultra-short chit-chat (`<= 15` characters) with zero digits, URLs, or offer/benefit signals.
        guard combined.count <= maxShortChitChatCharacters else { return false }
        if containsDigitOrSignal(combined) {
            return false
        }
        return true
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
