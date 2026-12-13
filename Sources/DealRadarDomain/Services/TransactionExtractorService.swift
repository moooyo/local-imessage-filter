import CryptoKit
import Foundation

/// Deterministic, strictly local transaction alert gate and parser for Chinese bank & payment SMS.
public enum TransactionExtractorService {

    // MARK: - Hard Negative & Signal Keywords

    private static let otpMarkers: [String] = [
        "验证码", "动态密码", "校验码", "动态码", "切勿告知", "切勿泄露", "不要告诉他人", "请勿泄露"
    ]

    private static let nonSpendMarkers: [String] = [
        "取件码", "菜鸟驿站", "丰巢", "快递已", "包裹已", "派送中",
        "账单已出", "本期账单", "账单金额", "最低还款", "应还金额", "最后还款日",
        "还款成功", "自动还款", "已还款", "还清", "账单分期", "分期申请",
        "授信额度", "额度调整", "临时额度", "固定额度", "调额", "提额",
        "信用卡申请", "已批核", "已寄出", "核卡成功", "激活卡片",
        // Declined, failed, pre-authorization, income, transfer, and cash withdrawal alerts are NOT settled spend.
        "交易失败", "扣款失败", "支付失败", "消费失败", "余额不足", "额度不足",
        "预授权", "已拒绝", "待支付", "转入", "存入", "工资", "代发",
        "取现", "提现", "取款", "转账", "汇款", "结息", "利息"
    ]

    private static let reversalVerbs: [String] = [
        "冲正", "撤销", "撤消", "取消交易", "交易取消"
    ]

    private static let refundVerbs: [String] = [
        "退款", "退货", "退回", "退单", "商户退款"
    ]

    private static let debitVerbs: [String] = [
        "快捷支付", "网上支付", "在线支付", "POS消费", "pos消费",
        "消费", "支出", "扣款", "付款", "支付", "刷卡", "交易"
    ]

    private static let creditCardCues: [String] = [
        "信用卡", "贷记卡", "龙卡信用卡", "白金卡", "运通卡", "双标卡", "可用额度", "可用信用额度", "信用额度"
    ]

    private static let debitCardCues: [String] = [
        "借记卡", "储蓄卡", "一卡通", "活期", "理财卡", "工资卡"
    ]

    private static let channelOnlyNames: Set<String> = [
        "微信支付", "微信", "财付通", "支付宝", "云闪付", "银联", "银联在线",
        "京东支付", "网银在线", "美团支付", "抖音支付", "合众易宝",
        "网联", "快捷支付", "网上支付", "在线支付", "apple pay", "苹果支付", "pos"
    ]

    // MARK: - Compiled Regular Expressions

    private static let balanceAndLimitRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(
            pattern: #"[，,。；;\s]*(?:活期|当前|账户|卡内|账面|可用)?余额[：:\s为]*(?:人民币|RMB|CNY|¥|\$)?\s*-?[\d,]+(?:\.\d{1,2})?\s*(?:元|人民币|RMB|CNY|美元|USD|港币|HKD)?"#
        ),
        try! NSRegularExpression(
            pattern: #"[，,。；;\s]*(?:当前|最新|剩余)?可用(?:信用)?额度[：:\s为]*(?:人民币|RMB|CNY|¥|\$)?\s*-?[\d,]+(?:\.\d{1,2})?\s*(?:元|人民币|RMB|CNY|美元|USD|港币|HKD)?"#
        ),
        try! NSRegularExpression(
            pattern: #"[，,。；;\s]*(?:剩余|当前)(?:信用)?额度[：:\s为]*(?:人民币|RMB|CNY|¥|\$)?\s*-?[\d,]+(?:\.\d{1,2})?\s*(?:元|人民币|RMB|CNY|美元|USD|港币|HKD)?"#
        )
    ]

    private static let monetaryAmountCheckRegex = try! NSRegularExpression(
        pattern: #"(?:(?:人民币|RMB|CNY|USD|美元|港币|港元|HKD|日元|JPY|欧元|EUR|¥|\$)\s*\d[\d,]*(?:\.\d{1,2})?|\d[\d,]*(?:\.\d{1,2})?\s*(?:元|美元|USD|港币|港元|HKD|日元|JPY|欧元|EUR))"#
    )

    private static let promoFooterRegex = try! NSRegularExpression(
        pattern: #"(?:【(?:活动|推荐|优惠|提醒|福利)】|温馨提示|活动详情|点击报名)"#
    )

    private static let promoThresholdVerbRegex = try! NSRegularExpression(
        pattern: #"(?:(?:累计|单笔|每)?(?:消费|刷卡|支付|付款|交易)(?:满|达标|达|即|享|送|返|领|抽|赢)|刷卡金|消费金|消费券|支付券|支付密码|交易密码|立减金)"#
    )

    /// Requires explicit card-tail markers or punctuation separators (never matching years like `2026年` or amounts like `1000元`).
    private static let cardLast4Regexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:尾号|尾数|末四位|卡号后四位)[：:\s为\*]{0,3}(\d{4})(?!\d)(?![年元])"#),
        try! NSRegularExpression(pattern: #"(?:卡号|账户|账号|帐号|信用卡|借记卡|储蓄卡|龙卡|银行卡)[：:\s（(\*]{0,2}(\d{4})(?!\d)(?![年元美港日欧\.])"#),
        try! NSRegularExpression(pattern: #"\*+(\d{4})(?!\d)(?![年元])"#)
    ]

    private static let prefixedAmountRegex = try! NSRegularExpression(
        pattern: #"(人民币|RMB|CNY|美元|USD|港币|港元|HKD|日元|JPY|欧元|EUR|¥|\$)\s*(\d[\d,]*(?:\.\d{1,2})?)\s*(元|美元|港币|港元|日元|欧元)?"#
    )

    private static let suffixedAmountRegex = try! NSRegularExpression(
        pattern: #"(\d[\d,]*(?:\.\d{1,2})?)\s*(美元|USD|港币|港元|HKD|日元|JPY|欧元|EUR|人民币|RMB|CNY|元)"#
    )

    private static let verbAmountRegex = try! NSRegularExpression(
        pattern: #"(?:消费|支出|扣款|付款|支付|退款|退货|冲正|撤销|撤消)[^\d]{0,12}?(\d[\d,]*(?:\.\d{1,2})?)"#
    )

    private static let merchantExplicitRegex = try! NSRegularExpression(
        pattern: #"(?:交易商户|商户名称|商户)[：:]\s*([^\s，,。；;（(）)\n【】]{1,32})"#
    )

    private static let merchantAtVerbRegex = try! NSRegularExpression(
        pattern: #"在([^，,。；;\n【】]{1,28}?)(?:消费|支出|付款|支付(?![\-－/])|退款|退货|交易)"#
    )

    private static let merchantParenRegex = try! NSRegularExpression(
        pattern: #"(?:支出|消费|付款|退款|退货)[（(]([^）)\n]{1,32})[）)]"#
    )

    private static let merchantToPayRegex = try! NSRegularExpression(
        pattern: #"向([^，,。；;\n【】]{1,28}?)(?:付款|支付|消费)"#
    )

    private static let fullDateTimeRegex = try! NSRegularExpression(
        pattern: #"(\d{4})[年\-/](\d{1,2})[月\-/](\d{1,2})日?\s*(?:(\d{1,2})[:时](\d{1,2})(?:[:分](\d{1,2}))?)?"#
    )

    private static let monthDayTimeRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})月(\d{1,2})日\s*(?:(\d{1,2})[:时](\d{1,2})(?:[:分](\d{1,2}))?)?"#
    )

    // MARK: - Public API

    /// Fast (<1ms) deterministic gate that rejects OTPs, delivery pickup codes, billing statements,
    /// repayment notices, and pure promotional texts while requiring canonical financial issuer grounding.
    public static func isCandidateTransactionMessage(sender: String, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return false }

        for marker in otpMarkers where trimmed.contains(marker) {
            return false
        }

        for marker in nonSpendMarkers where trimmed.contains(marker) {
            return false
        }

        guard groundIssuer(sender: sender, text: trimmed) != nil else {
            return false
        }

        let primaryClause = extractPrimaryClause(from: sanitizeBalanceAndLimits(in: trimmed))
        guard hasSettledTransactionVerb(in: primaryClause) else {
            return false
        }

        let nsRange = NSRange(primaryClause.startIndex..<primaryClause.endIndex, in: primaryClause)
        guard monetaryAmountCheckRegex.firstMatch(in: primaryClause, range: nsRange) != nil else {
            return false
        }

        return true
    }

    /// Strips account balances (`余额...元`) and available credit limits (`可用额度...元`)
    /// so sensitive balance figures are never stored in `TransactionEvent.sanitizedSnippet`.
    public static func sanitizeBalanceAndLimits(in text: String) -> String {
        var result = text
        for regex in balanceAndLimitRegexes {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        // Collapse repeated punctuation or whitespace left behind by removal.
        result = result.replacingOccurrences(of: "，，", with: "，")
        result = result.replacingOccurrences(of: "，。", with: "。")
        result = result.replacingOccurrences(of: "。。", with: "。")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Deterministically parses a bank or payment SMS into a canonical `TransactionEvent`.
    public static func extract(
        sender: String,
        text: String,
        receivedAt: Date,
        sourceMessageID: String
    ) -> TransactionEvent? {
        guard isCandidateTransactionMessage(sender: sender, text: text) else {
            return nil
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let grounded = groundIssuer(sender: sender, text: trimmed) else {
            return nil
        }

        // Infer card kind before scrubbing credit limit clauses, because "可用额度" signals a credit card.
        let cardKind = extractCardKind(from: trimmed)

        // Resolve underlying bank when a payment platform (Alipay / WeChat Pay / UnionPay) sends the alert.
        let (canonicalIssuerName, inferredPlatformChannel) = resolveIssuerAndPlatformChannel(
            grounded: grounded,
            text: trimmed
        )

        let sanitized = sanitizeBalanceAndLimits(in: trimmed)
        let primaryClause = extractPrimaryClause(from: sanitized)

        let direction = extractDirection(from: primaryClause)
        guard let (amount, currency) = extractAmountAndCurrency(from: primaryClause), amount > 0 else {
            return nil
        }

        let cardLast4 = extractCardLast4(from: primaryClause)
        let channel = extractChannel(from: primaryClause, platformFallback: inferredPlatformChannel)
        let merchantName = extractMerchantName(from: primaryClause)
        let transactionTime = extractTransactionTime(from: primaryClause, receivedAt: receivedAt)

        let dedupHash = computeDedupHash(
            issuerName: canonicalIssuerName,
            cardLast4: cardLast4,
            transactionTime: transactionTime,
            amount: amount,
            currency: currency,
            direction: direction
        )

        let snippet = sanitized.count > 240 ? String(sanitized.prefix(240)) : sanitized
        let confidence: Double = (cardLast4 != nil) ? 0.95 : 0.90

        return TransactionEvent(
            issuerName: canonicalIssuerName,
            cardLast4: cardLast4,
            cardKind: cardKind,
            transactionTime: transactionTime,
            amount: amount,
            currency: currency,
            direction: direction,
            channel: channel,
            merchantName: merchantName,
            sourceMessageID: sourceMessageID,
            dedupHash: dedupHash,
            sanitizedSnippet: snippet,
            confidence: confidence,
            extractionMethod: .deterministic
        )
    }

    /// Computes a deterministic SHA-256 deduplication hash bucketed to 2-minute (120s) windows
    /// so duplicate bank SMS + payment platform notifications collapse cleanly.
    public static func computeDedupHash(
        issuerName: String,
        cardLast4: String?,
        transactionTime: Date,
        amount: Double,
        currency: String,
        direction: TransactionDirection
    ) -> String {
        let bucket = Int(floor(transactionTime.timeIntervalSince1970 / 120.0))
        let amountCents = Int((amount * 100.0).rounded())
        let canonicalIssuer = IssuerRegistry.canonicalName(for: issuerName)
        let normalizedLast4 = cardLast4 ?? ""
        let normalizedCurrency = currency.uppercased()
        let raw = "\(canonicalIssuer)|\(normalizedLast4)|\(bucket)|\(amountCents)|\(normalizedCurrency)|\(direction.rawValue)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Grounds a sender + message text to a canonical financial issuer via `IssuerRegistry`.
    public static func groundIssuer(sender: String, text: String) -> CanonicalIssuer? {
        let allowedDomains: Set<DealDomain> = [.bank, .payment, .cardNetwork]

        if let senderIssuer = IssuerRegistry.matchSenderShortcode(sender),
           allowedDomains.contains(senderIssuer.domain) {
            return senderIssuer
        }

        let hints = IssuerRegistry.extractGroundingHints(sender: sender, text: text, ocrText: "")
        for signature in hints.bracketSignatures {
            if let matched = matchCanonicalIssuer(name: signature, allowedDomains: allowedDomains) {
                return matched
            }
        }

        // Fallback: check explicit financial issuer names or aliases embedded in the SMS body.
        let lowered = text.lowercased()
        for issuer in IssuerRegistry.allIssuers where allowedDomains.contains(issuer.domain) {
            if text.contains(issuer.canonicalName) {
                return issuer
            }
            for alias in issuer.aliases where alias.count >= 2 {
                // Avoid short ASCII aliases causing false matches inside URLs/words.
                if alias.allSatisfy(\.isASCII) {
                    if alias.count >= 4 && lowered.contains(alias.lowercased()) {
                        return issuer
                    }
                } else if text.contains(alias) {
                    return issuer
                }
            }
        }

        return nil
    }

    // MARK: - Internal Helpers

    private static func matchCanonicalIssuer(
        name: String,
        allowedDomains: Set<DealDomain>
    ) -> CanonicalIssuer? {
        let canonical = IssuerRegistry.canonicalName(for: name)
        return IssuerRegistry.allIssuers.first {
            allowedDomains.contains($0.domain) && $0.canonicalName == canonical
        }
    }

    private static func resolveIssuerAndPlatformChannel(
        grounded: CanonicalIssuer,
        text: String
    ) -> (issuerName: String, platformChannel: PaymentChannel?) {
        let platformChannel: PaymentChannel? = switch grounded.canonicalName {
        case "支付宝": .alipay
        case "微信支付": .wechatPay
        case "云闪付", "中国银联": .unionPay
        case "Apple Pay": .applePay
        case "京东支付": .jdPay
        case "美团支付": .meituanPay
        case "抖音支付": .douyinPay
        default: nil
        }

        guard grounded.domain == .payment || grounded.domain == .cardNetwork else {
            return (grounded.canonicalName, nil)
        }

        // If a payment-platform alert names an underlying bank (e.g. "（招商银行信用卡8848）"),
        // promote the bank as canonical issuer while keeping the platform as PaymentChannel.
        for bank in IssuerRegistry.allIssuers where bank.domain == .bank {
            if text.contains(bank.canonicalName) {
                return (bank.canonicalName, platformChannel)
            }
            for alias in bank.aliases where !alias.allSatisfy(\.isASCII) && alias.count >= 2 {
                if text.contains(alias) {
                    return (bank.canonicalName, platformChannel)
                }
            }
        }

        return (grounded.canonicalName, platformChannel)
    }

    private static func extractPrimaryClause(from text: String) -> String {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if let match = promoFooterRegex.firstMatch(in: text, range: nsRange),
           let range = Range(match.range, in: text) {
            let prefix = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.count >= 8 {
                return prefix
            }
        }
        return text
    }

    private static func hasSettledTransactionVerb(in text: String) -> Bool {
        // Remove promotional threshold phrases like "消费满5000元" or "累计消费" before checking verbs.
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let stripped = promoThresholdVerbRegex.stringByReplacingMatches(in: text, range: nsRange, withTemplate: "")

        let allVerbs = reversalVerbs + refundVerbs + debitVerbs
        return allVerbs.contains { stripped.contains($0) }
    }

    private static func extractCardKind(from text: String) -> CardKind {
        for cue in creditCardCues where text.contains(cue) {
            return .credit
        }
        for cue in debitCardCues where text.contains(cue) {
            return .debit
        }
        return .unknown
    }

    private static func extractDirection(from text: String) -> TransactionDirection {
        for verb in reversalVerbs where text.contains(verb) {
            return .reversal
        }
        for verb in refundVerbs where text.contains(verb) {
            return .refund
        }
        return .debit
    }

    private static func extractCardLast4(from text: String) -> String? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in cardLast4Regexes {
            if let match = regex.firstMatch(in: text, range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        return nil
    }

    private static func extractAmountAndCurrency(from text: String) -> (Double, String)? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

        // 1. Explicit currency prefix (e.g. "人民币42.50元", "USD 19.99", "RMB 66.00元", "$12.50").
        for match in prefixedAmountRegex.matches(in: text, range: nsRange) {
            guard match.numberOfRanges >= 3,
                  let fullRange = Range(match.range, in: text),
                  let currRange = Range(match.range(at: 1), in: text),
                  let numRange = Range(match.range(at: 2), in: text) else { continue }
            if isPrecededByPromoThreshold(in: text, before: fullRange.lowerBound) {
                continue
            }
            if let value = parseNumber(String(text[numRange])), value > 0 {
                let currency = normalizeCurrency(String(text[currRange]))
                return (value, currency)
            }
        }

        // 2. Number followed by currency suffix (e.g. "128.00元", "19.99美元").
        for match in suffixedAmountRegex.matches(in: text, range: nsRange) {
            guard match.numberOfRanges >= 3,
                  let fullRange = Range(match.range, in: text),
                  let numRange = Range(match.range(at: 1), in: text),
                  let currRange = Range(match.range(at: 2), in: text) else { continue }
            if isPrecededByPromoThreshold(in: text, before: fullRange.lowerBound) {
                continue
            }
            if let value = parseNumber(String(text[numRange])), value > 0 {
                let currency = normalizeCurrency(String(text[currRange]))
                return (value, currency)
            }
        }

        // 3. Fallback: movement verb closely followed by numeric amount.
        if let match = verbAmountRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 2,
           let numRange = Range(match.range(at: 1), in: text),
           let value = parseNumber(String(text[numRange])),
           value > 0 {
            return (value, "CNY")
        }

        return nil
    }

    private static func isPrecededByPromoThreshold(in text: String, before index: String.Index) -> Bool {
        guard index > text.startIndex else { return false }
        let prev = text[text.index(before: index)]
        return prev == "满" || prev == "达"
    }

    private static func parseNumber(_ raw: String) -> Double? {
        Double(raw.replacingOccurrences(of: ",", with: ""))
    }

    private static func normalizeCurrency(_ raw: String) -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch token {
        case "USD", "美元", "$":
            return "USD"
        case "HKD", "港币", "港元":
            return "HKD"
        case "JPY", "日元":
            return "JPY"
        case "EUR", "欧元":
            return "EUR"
        default:
            return "CNY"
        }
    }

    private static func extractChannel(
        from text: String,
        platformFallback: PaymentChannel?
    ) -> PaymentChannel {
        let lowered = text.lowercased()

        // Explicit Apple Pay takes precedence even inside a UnionPay / bank SMS.
        if lowered.contains("apple pay") || lowered.contains("applepay") || text.contains("苹果支付") || text.contains("手机Pay") {
            return .applePay
        }
        if text.contains("微信支付") || text.contains("微信") || text.contains("财付通")
            || lowered.contains("wechat") || lowered.contains("tenpay") {
            return .wechatPay
        }
        if text.contains("支付宝") || lowered.contains("alipay") || text.contains("蚂蚁花呗") || text.contains("蚂蚁借呗") {
            return .alipay
        }
        // Note: "网联" (NUCC) clears WeChat Pay / Alipay transactions, NOT UnionPay / Cloud QuickPass.
        if text.contains("云闪付") || text.contains("银联") || lowered.contains("unionpay") {
            return .unionPay
        }
        if text.contains("京东支付") || text.contains("京东白条") || text.contains("网银在线") || lowered.contains("jdpay") {
            return .jdPay
        }
        if text.contains("美团支付") || text.contains("美团月付") || lowered.contains("meituanpay") {
            return .meituanPay
        }
        if text.contains("抖音支付") || text.contains("字节跳动支付") || text.contains("合众易宝") || lowered.contains("douyinpay") {
            return .douyinPay
        }
        if let platformFallback {
            return platformFallback
        }
        let withoutRewardNouns = text.replacingOccurrences(of: "刷卡金", with: "")
        let hasPOSWord = lowered.range(of: #"(?<![a-z])pos(?![a-z])"#, options: .regularExpression) != nil
        if hasPOSWord || withoutRewardNouns.contains("刷卡") || text.contains("实体商户") {
            return .pos
        }
        if text.contains("快捷支付") || text.contains("网上支付") || text.contains("在线支付")
            || text.contains("网银") || text.contains("京东") || text.contains("美团")
            || text.contains("淘宝") || text.contains("天猫") || text.contains("拼多多") {
            return .online
        }
        return .unknown
    }

    private static func extractMerchantName(from text: String) -> String? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

        if let match = merchantExplicitRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: text),
           let cleaned = cleanMerchantName(String(text[range])) {
            return cleaned
        }

        if let match = merchantAtVerbRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: text),
           let cleaned = cleanMerchantName(String(text[range])) {
            return cleaned
        }

        if let match = merchantParenRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: text),
           let cleaned = cleanMerchantName(String(text[range])) {
            return cleaned
        }

        if let match = merchantToPayRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: text),
           let cleaned = cleanMerchantName(String(text[range])) {
            return cleaned
        }

        return nil
    }

    private static func cleanMerchantName(_ raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。；;（）()")))
        guard !candidate.isEmpty else { return nil }

        // Split gateway-prefixed strings such as "支付宝-星巴克", "财付通-美团", "微信支付-星巴克".
        let separators: [Character] = ["-", "－", "/"]
        for sep in separators where candidate.contains(sep) {
            let parts = candidate.split(separator: sep, maxSplits: 1).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if parts.count == 2, channelOnlyNames.contains(parts[0].lowercased()), !parts[1].isEmpty {
                candidate = parts[1]
                break
            }
        }

        if channelOnlyNames.contains(candidate.lowercased()) {
            return nil
        }
        return candidate.isEmpty ? nil : candidate
    }

    private static func extractTransactionTime(from text: String, receivedAt: Date) -> Date {
        let calendar = Calendar.current
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

        // 1. Full date with year (e.g. "2026年04月12日14:23").
        if let match = fullDateTimeRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 4,
           let yRange = Range(match.range(at: 1), in: text),
           let mRange = Range(match.range(at: 2), in: text),
           let dRange = Range(match.range(at: 3), in: text),
           let year = Int(text[yRange]),
           let month = Int(text[mRange]),
           let day = Int(text[dRange]) {
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = day
            if match.numberOfRanges >= 6,
               match.range(at: 4).location != NSNotFound,
               match.range(at: 5).location != NSNotFound,
               let hRange = Range(match.range(at: 4), in: text),
               let minRange = Range(match.range(at: 5), in: text) {
                comps.hour = Int(text[hRange])
                comps.minute = Int(text[minRange])
                if match.numberOfRanges >= 7,
                   match.range(at: 6).location != NSNotFound,
                   let sRange = Range(match.range(at: 6), in: text) {
                    comps.second = Int(text[sRange])
                }
            } else {
                comps.hour = calendar.component(.hour, from: receivedAt)
                comps.minute = calendar.component(.minute, from: receivedAt)
            }
            if let date = calendar.date(from: comps) {
                return date
            }
        }

        // 2. Month & day without year (e.g. "04月12日14:23" or "04月12日14时23分").
        if let match = monthDayTimeRegex.firstMatch(in: text, range: nsRange),
           match.numberOfRanges >= 3,
           let mRange = Range(match.range(at: 1), in: text),
           let dRange = Range(match.range(at: 2), in: text),
           let month = Int(text[mRange]),
           let day = Int(text[dRange]) {
            let baseYear = calendar.component(.year, from: receivedAt)
            let hour: Int
            let minute: Int
            if match.numberOfRanges >= 5,
               match.range(at: 3).location != NSNotFound,
               match.range(at: 4).location != NSNotFound,
               let hRange = Range(match.range(at: 3), in: text),
               let minRange = Range(match.range(at: 4), in: text),
               let h = Int(text[hRange]),
               let min = Int(text[minRange]) {
                hour = h
                minute = min
            } else {
                hour = calendar.component(.hour, from: receivedAt)
                minute = calendar.component(.minute, from: receivedAt)
            }

            // Pick the year closest to `receivedAt` to handle Dec 31 / Jan 1 boundaries cleanly.
            var bestDate: Date?
            var bestDistance = TimeInterval.greatestFiniteMagnitude
            for candidateYear in [baseYear - 1, baseYear, baseYear + 1] {
                var comps = DateComponents()
                comps.year = candidateYear
                comps.month = month
                comps.day = day
                comps.hour = hour
                comps.minute = minute
                if let candidate = calendar.date(from: comps) {
                    let distance = abs(candidate.timeIntervalSince(receivedAt))
                    if distance < bestDistance {
                        bestDistance = distance
                        bestDate = candidate
                    }
                }
            }
            if let bestDate {
                return bestDate
            }
        }

        return receivedAt
    }
}
