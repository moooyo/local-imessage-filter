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
