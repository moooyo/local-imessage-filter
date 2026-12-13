import CryptoKit
import DealRadarCore
import Foundation

/// Deterministic, format-preserving PII redactor and residual-leak auditor for SMS and offer text.
/// Preserves official SMS shortcodes registered in `IssuerRegistry` and `【...】` institution signature brackets.
public enum PIISanitizer {
    public static let redactedMobile = "13800000000"
    public static let redactedMaskedMobile = "138****0000"
    public static let redactedEmail = "user@example.invalid"
    public static let redactedChineseID = "11010119900101000X"

    private static let officialShortcodes: Set<String> = {
        Set(IssuerRegistry.allIssuers.flatMap(\.smsShortcodes))
    }()

    private static let shortURLHosts: Set<String> = [
        "t.cn", "dpurl.cn", "u.jd.com", "3.cn", "m.tb.cn", "e.tb.cn",
        "bit.ly", "tinyurl.com", "dwz.cn", "suo.im", "url.cn", "c.tb.cn", "s.click.taobao.com"
    ]

    private static let bracketRegex = try! NSRegularExpression(pattern: #"【[^【】\n]+】"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>\"'）】》\]]+"#)
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    )
    private static let chineseIDRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])([1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx])(?![A-Za-z0-9])"#
    )
    private static let fullCardRegex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(\d{16,19})(?![A-Za-z0-9])"#)
    private static let accountNumberRegex = try! NSRegularExpression(
        pattern: #"(账号|帐号|账户|卡号|保单号|客户号)([：:\s为是]{0,4})(\d{10,15})(?!\d)"#
    )
    private static let cardLast4Regex = try! NSRegularExpression(
        pattern: #"(尾号|卡号后四位|末四位)([：:\s]*)(\d{4})(?!\d)"#
    )
    private static let salutationNameRegex = try! NSRegularExpression(
        pattern: #"(尊敬的|亲爱的)([\p{Han}]{1,4})(先生|女士|小姐|客户)"#
    )
    private static let internationalOrFormattedMobileRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:(?:\+?86[\s\-]?)(1[3-9]\d)[\s\-]?(\d{4})[\s\-]?(\d{4})|(1[3-9]\d)[\s\-](\d{4})[\s\-](\d{4})|(1[3-9]\d{9}))(?!\d)"#
    )
    private static let maskedMobileRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(1[3-9]\d\*{4}\d{4})(?!\d)"#
    )
    private static let otpAfterKeywordRegex = try! NSRegularExpression(
        pattern: #"(验证码|动态码|校验码|动态密码|确认码|取件码|OTP|otp)([：:\s为是]{0,4})(\d{4,8})(?!\d)"#
    )
    private static let otpBeforeKeywordRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{4,8})([是为\s]{1,4}(?:您的)?(?:短信)?(?:验证码|动态码|校验码|动态密码|OTP|otp))"#
    )
    private static let couponCodeRegex = try! NSRegularExpression(
        pattern: #"(兑换码|券码|激活码|卡密|优惠码|promo\s+code|voucher\s+code|coupon\s+code|code)([：:\s为是]{1,4})([A-Za-z0-9][A-Za-z0-9\-]{3,23})"#,
        options: [.caseInsensitive]
    )
    private static let passphraseAfterKeywordRegex = try! NSRegularExpression(
        pattern: #"(口令)([：:\s为是]{1,4})([A-Za-z0-9][A-Za-z0-9\-]{3,23})"#
    )
    private static let symbolPassphraseRegex = try! NSRegularExpression(
        pattern: #"([#￥¥])([A-Za-z0-9]{4,24})\1"#
    )

    private static let trailingURLPunctuation = CharacterSet(charactersIn: ".,;:!?，。；：！？")

    /// Sanitizes an SMS or offer body text deterministically while preserving official shortcodes and `【...】` signatures.
    public static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        var output = text
        output = redactURLs(in: output)
        output = redactEmails(in: output)
        output = redactChineseIDs(in: output)
        output = redactFullCardNumbers(in: output)
        output = redactAccountNumbers(in: output)
        output = redactCardLast4(in: output)
        output = redactSalutationNames(in: output)
        output = redactMobileNumbers(in: output)
        output = redactOTPCodes(in: output)
        output = redactCouponCodes(in: output)
        output = redactSymbolPassphrases(in: output)
        return output
    }

    /// Sanitizes an SMS/iMessage sender identifier while preserving official shortcodes and carrier gateways.
    public static func sanitizeSender(_ sender: String) -> String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sender }
        if isProtectedOfficialShortcode(trimmed) {
            return trimmed
        }
        var output = redactEmails(in: trimmed)
        output = redactMobileNumbers(in: output)
        return output
    }

    /// Returns `true` when `token` is an official SMS shortcode or a `106*` carrier gateway carrying one.
    public static func isProtectedOfficialShortcode(_ token: String) -> Bool {
        let digits = token.filter(\.isNumber)
        guard digits.count >= 5 else { return false }
        if officialShortcodes.contains(digits) {
            return true
        }
        if IssuerRegistry.matchSenderShortcode(digits) != nil {
            return true
        }
        if digits.hasPrefix("106") {
            for code in officialShortcodes where code.count >= 5 && digits.contains(code) {
                return true
            }
        }
        return false
    }

    /// A localized sensitive span inside a text string (used by character-level Vision image redaction).
    public struct SensitiveSpan: Equatable, Sendable {
        public let kind: String
        public let range: Range<String.Index>
        public let matchedText: String

        public init(kind: String, range: Range<String.Index>, matchedText: String) {
            self.kind = kind
            self.range = range
            self.matchedText = matchedText
        }
    }

    /// Finds character-level sensitive value spans inside `text` while skipping protected `【...】` signatures,
    /// official shortcodes, and already-redacted synthetic placeholders.
    public static func findSensitiveSpans(
        in text: String,
        includeURLs: Bool = true
    ) -> [SensitiveSpan] {
        guard !text.isEmpty else { return [] }
        let protectedRanges = protectedBracketRanges(in: text)
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var spans: [SensitiveSpan] = []

        func appendSpan(kind: String, nsRange: NSRange) {
            guard nsRange.location != NSNotFound, nsRange.length > 0 else { return }
            guard !overlapsAny(nsRange, protectedRanges: protectedRanges) else { return }
            guard let swiftRange = Range(nsRange, in: text) else { return }
            let token = String(text[swiftRange])
            guard !token.isEmpty else { return }
            spans.append(SensitiveSpan(kind: kind, range: swiftRange, matchedText: token))
        }

        if includeURLs {
            for match in urlRegex.matches(in: text, range: fullRange) {
                guard let swiftRange = Range(match.range, in: text) else { continue }
                let raw = String(text[swiftRange]).trimmingCharacters(in: trailingURLPunctuation)
                let host = URL(string: raw)?.host?.lowercased() ?? ""
                if host.hasSuffix(".invalid") || host == "example.invalid" { continue }
                appendSpan(kind: "url", nsRange: match.range)
            }
        }

        for match in emailRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let email = String(text[swiftRange]).lowercased()
            if email.hasSuffix("@example.invalid") { continue }
            appendSpan(kind: "email", nsRange: match.range)
        }

        for match in chineseIDRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let id = String(text[swiftRange])
            if id.uppercased() == redactedChineseID || isProtectedOfficialShortcode(id) { continue }
            appendSpan(kind: "chinese_id", nsRange: match.range)
        }

        for match in fullCardRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let digits = String(text[swiftRange])
            if isProtectedOfficialShortcode(digits) { continue }
            let syntheticCard = "622202" + String(repeating: "0", count: max(0, digits.count - 6))
            if digits == syntheticCard { continue }
            appendSpan(kind: "card_number", nsRange: match.range)
        }

        for match in accountNumberRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 3,
                  let digits = captureGroup(3, in: match, source: text) else { continue }
            if isProtectedOfficialShortcode(digits) || digits.allSatisfy({ $0 == "0" }) { continue }
            appendSpan(kind: "account_number", nsRange: match.range(at: 3))
        }

        for match in cardLast4Regex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 3,
                  let digits = captureGroup(3, in: match, source: text) else { continue }
            if digits == "0000" { continue }
            appendSpan(kind: "card_last4", nsRange: match.range(at: 3))
        }

        let genericDescriptors: Set<String> = ["持卡", "贵宾", "白金", "钻石", "金卡", "信用卡", "尊享", "星级", "会员", "用户", "张"]
        for match in salutationNameRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 2,
                  let name = captureGroup(2, in: match, source: text) else { continue }
            if genericDescriptors.contains(name) { continue }
            appendSpan(kind: "person_name", nsRange: match.range(at: 2))
        }

        for match in internationalOrFormattedMobileRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange])
            if isProtectedOfficialShortcode(raw) { continue }
            let digitsOnly = raw.filter(\.isNumber)
            let normalized = digitsOnly.hasPrefix("86") && digitsOnly.count == 13
                ? String(digitsOnly.dropFirst(2))
                : digitsOnly
            if normalized == redactedMobile { continue }
            appendSpan(kind: "mobile", nsRange: match.range)
        }

        for match in maskedMobileRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            if String(text[swiftRange]) == redactedMaskedMobile { continue }
            appendSpan(kind: "masked_mobile", nsRange: match.range)
        }

        for match in otpAfterKeywordRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 3,
                  let digits = captureGroup(3, in: match, source: text) else { continue }
            if isProtectedOfficialShortcode(digits) || digits.allSatisfy({ $0 == "0" }) { continue }
            appendSpan(kind: "otp", nsRange: match.range(at: 3))
        }

        for match in otpBeforeKeywordRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 1,
                  let digits = captureGroup(1, in: match, source: text) else { continue }
            if isProtectedOfficialShortcode(digits) || digits.allSatisfy({ $0 == "0" }) { continue }
            appendSpan(kind: "otp", nsRange: match.range(at: 1))
        }

        for match in couponCodeRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 3,
                  let code = captureGroup(3, in: match, source: text) else { continue }
            if isProtectedOfficialShortcode(code) || code == redactCodePreservingFormat(code) { continue }
            appendSpan(kind: "coupon_code", nsRange: match.range(at: 3))
        }

        for match in passphraseAfterKeywordRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 3,
                  let code = captureGroup(3, in: match, source: text) else { continue }
            if isProtectedOfficialShortcode(code) || code == redactCodePreservingFormat(code) { continue }
            appendSpan(kind: "passphrase", nsRange: match.range(at: 3))
        }

        for match in symbolPassphraseRegex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges > 2,
                  let inner = captureGroup(2, in: match, source: text) else { continue }
            if inner == redactCodePreservingFormat(inner) { continue }
            appendSpan(kind: "symbol_passphrase", nsRange: match.range(at: 2))
        }

        return spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Audits text (typically a fixture case) for residual unredacted PII such as real URLs, emails,
    /// mobile numbers, 18-digit IDs, card last-4s, or real card numbers. Returns human-readable leak descriptions.
    public static func auditForResidualPII(_ text: String, isSender: Bool = false) -> [String] {
        guard !text.isEmpty else { return [] }
        if isSender && isProtectedOfficialShortcode(text) {
            return []
        }

        var leaks: [String] = []
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        for match in urlRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange]).trimmingCharacters(in: trailingURLPunctuation)
            let host = URL(string: raw)?.host?.lowercased() ?? ""
            if !host.hasSuffix(".invalid") && host != "example.invalid" {
                leaks.append("Unredacted URL host '\(host)'")
            }
        }

        for match in emailRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let email = String(text[swiftRange]).lowercased()
            if !email.hasSuffix("@example.invalid") {
                leaks.append("Unredacted email address '\(email)'")
            }
        }

        for match in chineseIDRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let id = String(text[swiftRange])
            if id.uppercased() != redactedChineseID {
                leaks.append("Unredacted 18-digit Chinese ID")
            }
        }

        for match in fullCardRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let digits = String(text[swiftRange])
            if isProtectedOfficialShortcode(digits) { continue }
            let syntheticCard = "622202" + String(repeating: "0", count: max(0, digits.count - 6))
            if digits != syntheticCard {
                leaks.append("Unredacted card/account number (\(digits.count) digits)")
            }
        }

        for match in cardLast4Regex.matches(in: text, range: fullRange) {
            if let digits = captureGroup(3, in: match, source: text), digits != "0000" {
                leaks.append("Unredacted card last-4 digits")
            }
        }

        for match in internationalOrFormattedMobileRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange])
            if isProtectedOfficialShortcode(raw) { continue }
            let digitsOnly = raw.filter(\.isNumber)
            let normalized = digitsOnly.hasPrefix("86") && digitsOnly.count == 13
                ? String(digitsOnly.dropFirst(2))
                : digitsOnly
            if normalized != redactedMobile {
                leaks.append("Unredacted mobile number")
            }
        }

        for match in maskedMobileRegex.matches(in: text, range: fullRange) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            if String(text[swiftRange]) != redactedMaskedMobile {
                leaks.append("Unredacted masked mobile number")
            }
        }

        return leaks
    }

    // MARK: - Redaction Passes

    /// Format-preserving deterministic URL redaction:
    /// - Known short-URL domains -> `https://t.invalid/r/<8-hex>`
    /// - All other domains       -> `https://example.invalid/r/<8-hex>`
    /// Preserves short-URL signal and keeps distinct URLs in the same message uniquely identifiable.
    public static func redactedURL(for rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: trailingURLPunctuation)
        let host = URL(string: trimmed)?.host?.lowercased() ?? ""
        let digest = SHA256.hash(data: Data(trimmed.utf8))
        let shortHex = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        let syntheticHost = shortURLHosts.contains(host) ? "t.invalid" : "example.invalid"
        return "https://\(syntheticHost)/r/\(shortHex)"
    }

    private static func redactURLs(in text: String) -> String {
        replaceMatches(in: text, regex: urlRegex) { fullMatch, _, _ in
            let trimmed = fullMatch.trimmingCharacters(in: trailingURLPunctuation)
            guard !trimmed.isEmpty else { return nil }
            let trailing = String(fullMatch.dropFirst(trimmed.count))
            return redactedURL(for: trimmed) + trailing
        }
    }

    private static func redactEmails(in text: String) -> String {
        replaceMatches(in: text, regex: emailRegex) { _, _, _ in
            redactedEmail
        }
    }

    private static func redactChineseIDs(in text: String) -> String {
        replaceMatches(in: text, regex: chineseIDRegex) { fullMatch, _, _ in
            guard !isProtectedOfficialShortcode(fullMatch) else { return nil }
            return redactedChineseID
        }
    }

    private static func redactFullCardNumbers(in text: String) -> String {
        replaceMatches(in: text, regex: fullCardRegex) { fullMatch, _, _ in
            guard !isProtectedOfficialShortcode(fullMatch) else { return nil }
            let zeroCount = max(0, fullMatch.count - 6)
            return "622202" + String(repeating: "0", count: zeroCount)
        }
    }

    private static func redactAccountNumbers(in text: String) -> String {
        replaceMatches(in: text, regex: accountNumberRegex) { _, match, source in
            guard let keyword = captureGroup(1, in: match, source: source),
                  let separator = captureGroup(2, in: match, source: source),
                  let digits = captureGroup(3, in: match, source: source) else {
                return nil
            }
            guard !isProtectedOfficialShortcode(digits) else { return nil }
            return "\(keyword)\(separator)\(String(repeating: "0", count: digits.count))"
        }
    }

    private static func redactCardLast4(in text: String) -> String {
        replaceMatches(in: text, regex: cardLast4Regex) { _, match, source in
            guard let prefix = captureGroup(1, in: match, source: source),
                  let separator = captureGroup(2, in: match, source: source) else {
                return nil
            }
            return "\(prefix)\(separator)0000"
        }
    }

    private static func redactSalutationNames(in text: String) -> String {
        replaceMatches(in: text, regex: salutationNameRegex) { _, match, source in
            guard let greeting = captureGroup(1, in: match, source: source),
                  let name = captureGroup(2, in: match, source: source),
                  let title = captureGroup(3, in: match, source: source) else {
                return nil
            }
            // Do not rewrite generic non-name phrases like "尊敬的持卡人" or "尊敬的贵宾客户".
            let genericDescriptors: Set<String> = ["持卡", "贵宾", "白金", "钻石", "金卡", "信用卡", "尊享", "星级", "会员", "用户"]
            if genericDescriptors.contains(name) {
                return nil
            }
            return "\(greeting)张\(title)"
        }
    }

    private static func redactMobileNumbers(in text: String) -> String {
        var result = replaceMatches(in: text, regex: internationalOrFormattedMobileRegex) { fullMatch, _, _ in
            guard !isProtectedOfficialShortcode(fullMatch) else { return nil }
            return redactedMobile
        }
        result = replaceMatches(in: result, regex: maskedMobileRegex) { _, _, _ in
            redactedMaskedMobile
        }
        return result
    }

    private static func redactOTPCodes(in text: String) -> String {
        var result = replaceMatches(in: text, regex: otpAfterKeywordRegex) { _, match, source in
            guard let keyword = captureGroup(1, in: match, source: source),
                  let separator = captureGroup(2, in: match, source: source),
                  let digits = captureGroup(3, in: match, source: source) else {
                return nil
            }
            guard !isProtectedOfficialShortcode(digits) else { return nil }
            return "\(keyword)\(separator)\(String(repeating: "0", count: digits.count))"
        }
        result = replaceMatches(in: result, regex: otpBeforeKeywordRegex) { _, match, source in
            guard let digits = captureGroup(1, in: match, source: source),
                  let suffix = captureGroup(2, in: match, source: source) else {
                return nil
            }
            guard !isProtectedOfficialShortcode(digits) else { return nil }
            return "\(String(repeating: "0", count: digits.count))\(suffix)"
        }
        return result
    }

    private static func redactCouponCodes(in text: String) -> String {
        var result = replaceMatches(in: text, regex: couponCodeRegex) { _, match, source in
            guard let keyword = captureGroup(1, in: match, source: source),
                  let separator = captureGroup(2, in: match, source: source),
                  let code = captureGroup(3, in: match, source: source) else {
                return nil
            }
            if isProtectedOfficialShortcode(code) {
                return nil
            }
            return "\(keyword)\(separator)\(redactCodePreservingFormat(code))"
        }
        result = replaceMatches(in: result, regex: passphraseAfterKeywordRegex) { _, match, source in
            guard let keyword = captureGroup(1, in: match, source: source),
                  let separator = captureGroup(2, in: match, source: source),
                  let code = captureGroup(3, in: match, source: source) else {
                return nil
            }
            if isProtectedOfficialShortcode(code) {
                return nil
            }
            return "\(keyword)\(separator)\(redactCodePreservingFormat(code))"
        }
        return result
    }

    private static func redactSymbolPassphrases(in text: String) -> String {
        replaceMatches(in: text, regex: symbolPassphraseRegex) { _, match, source in
            guard let symbol = captureGroup(1, in: match, source: source),
                  let inner = captureGroup(2, in: match, source: source) else {
                return nil
            }
            return "\(symbol)\(redactCodePreservingFormat(inner))\(symbol)"
        }
    }

    /// Format-preserving deterministic code redaction: uppercase -> `X`, lowercase -> `x`, digit -> `0`, hyphens preserved.
    private static func redactCodePreservingFormat(_ code: String) -> String {
        var chars: [Character] = []
        chars.reserveCapacity(code.count)
        for ch in code {
            if ch.isASCII && ch.isUppercase {
                chars.append("X")
            } else if ch.isASCII && ch.isLowercase {
                chars.append("x")
            } else if ch.isASCII && ch.isNumber {
                chars.append("0")
            } else {
                chars.append(ch)
            }
        }
        return String(chars)
    }

    // MARK: - Protected Bracket Helpers

    private static func protectedBracketRanges(in text: String) -> [NSRange] {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return bracketRegex.matches(in: text, range: fullRange).map(\.range)
    }

    private static func overlapsAny(_ range: NSRange, protectedRanges: [NSRange]) -> Bool {
        for protected in protectedRanges {
            if NSIntersectionRange(range, protected).length > 0 {
                return true
            }
        }
        return false
    }

    private static func captureGroup(_ index: Int, in match: NSTextCheckingResult, source: String) -> String? {
        guard index < match.numberOfRanges,
              let range = Range(match.range(at: index), in: source) else {
            return nil
        }
        return String(source[range])
    }

    private static func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (String, NSTextCheckingResult, String) -> String?
    ) -> String {
        let protectedRanges = protectedBracketRanges(in: text)
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            if overlapsAny(match.range, protectedRanges: protectedRanges) {
                continue
            }
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let matchedText = String(text[swiftRange])
            if let replacement = transform(matchedText, match, text) {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }
}
