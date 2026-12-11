import DealRadarCore
import Foundation

/// Deterministic, format-preserving PII redactor for SMS and offer text.
/// Preserves official SMS shortcodes registered in `IssuerRegistry` and `【...】` institution signature brackets.
public enum PIISanitizer {
    public static let redactedURL = "https://example.invalid/redacted"
    public static let redactedMobile = "13800000000"
    public static let redactedMaskedMobile = "138****0000"

    private static let officialShortcodes: Set<String> = {
        Set(IssuerRegistry.allIssuers.flatMap(\.smsShortcodes))
    }()

    private static let bracketRegex = try! NSRegularExpression(pattern: #"【[^【】\n]+】"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>\"'）】》\]]+"#)
    private static let fullCardRegex = try! NSRegularExpression(pattern: #"(?<!\d)(\d{16,19})(?!\d)"#)
    private static let cardLast4Regex = try! NSRegularExpression(pattern: #"(尾号|卡号后四位|末四位)([：:\s]*)(\d{4})(?!\d)"#)
    private static let mobileRegex = try! NSRegularExpression(pattern: #"(?<!\d)(1[3-9]\d{9})(?!\d)"#)
    private static let maskedMobileRegex = try! NSRegularExpression(pattern: #"(?<!\d)(1[3-9]\d\*{4}\d{4})(?!\d)"#)
    private static let otpAfterKeywordRegex = try! NSRegularExpression(
        pattern: #"(验证码|动态码|校验码|动态密码|确认码|取件码|OTP|otp)([：:\s为是]{0,4})(\d{4,8})(?!\d)"#
    )
    private static let otpBeforeKeywordRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{4,8})([是为\s]{1,4}(?:您的)?(?:短信)?(?:验证码|动态码|校验码|动态密码|OTP|otp))"#
    )
    private static let couponCodeRegex = try! NSRegularExpression(
        pattern: #"(兑换码|券码|口令|激活码|卡密|优惠码)([：:\s为是]{0,4})([A-Za-z0-9][A-Za-z0-9\-]{3,23})"#
    )

    private static let trailingURLPunctuation = CharacterSet(charactersIn: ".,;:!?，。；：！？")

    /// Sanitizes an SMS or offer body text deterministically while preserving official shortcodes and `【...】` signatures.
    public static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        var output = text
        output = redactURLs(in: output)
        output = redactFullCardNumbers(in: output)
        output = redactCardLast4(in: output)
        output = redactMobileNumbers(in: output)
        output = redactOTPCodes(in: output)
        output = redactCouponCodes(in: output)
        return output
    }

    /// Sanitizes an SMS sender identifier while preserving official shortcodes recognized by `IssuerRegistry`.
    public static func sanitizeSender(_ sender: String) -> String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sender }
        if IssuerRegistry.matchSenderShortcode(trimmed) != nil {
            return trimmed
        }
        return redactMobileNumbers(in: trimmed)
    }

    /// Returns `true` when `token` is an official SMS shortcode or gateway recognized by `IssuerRegistry`.
    public static func isProtectedOfficialShortcode(_ token: String) -> Bool {
        let digits = token.filter(\.isNumber)
        guard !digits.isEmpty else { return false }
        if officialShortcodes.contains(digits) {
            return true
        }
        return IssuerRegistry.matchSenderShortcode(digits) != nil
    }

    // MARK: - Redaction Passes

    private static func redactURLs(in text: String) -> String {
        replaceMatches(in: text, regex: urlRegex) { fullMatch, _, _ in
            let trimmed = fullMatch.trimmingCharacters(in: trailingURLPunctuation)
            guard !trimmed.isEmpty else { return nil }
            let trailing = String(fullMatch.dropFirst(trimmed.count))
            return redactedURL + trailing
        }
    }

    private static func redactFullCardNumbers(in text: String) -> String {
        replaceMatches(in: text, regex: fullCardRegex) { fullMatch, _, _ in
            guard !isProtectedOfficialShortcode(fullMatch) else { return nil }
            let zeroCount = max(0, fullMatch.count - 6)
            return "622202" + String(repeating: "0", count: zeroCount)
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

    private static func redactMobileNumbers(in text: String) -> String {
        var result = replaceMatches(in: text, regex: mobileRegex) { fullMatch, _, _ in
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
        replaceMatches(in: text, regex: couponCodeRegex) { _, match, source in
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
