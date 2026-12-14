import Foundation

public enum OfferTemporalParser {

    // MARK: - Temporal Parsing, Explicit Deadlines & Cross-Year Rollover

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
            (#"(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]\s*(?:(?:零点|0点|24点|23[:：]59)?\s*(?:前|之前|截止|有效|前有效|前可|到期|过期|失效|清零))"#, 1, 2, 3, 2),
            (#"(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})\s*(?:(?:零点|0点|24点|23[:：]59)?\s*(?:前|之前|截止|有效|到期|过期|失效|清零))"#, 1, 2, 3, 2)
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

        // Deterministic end-of-month anchor for explicit single-month campaign/voucher windows
        // (e.g. "本月底前", "10月消费达标礼：10月累计消费满12000元", "2027年2月活动") when no specific day is written.
        if let anchorDate {
            func endOfMonth(year: Int, month: Int) -> Date? {
                var comps = DateComponents()
                comps.calendar = calendar
                comps.timeZone = TimeZone.current
                comps.year = year
                comps.month = month
                comps.day = 1
                guard let firstDay = calendar.date(from: comps),
                      let dayRange = calendar.range(of: .day, in: .month, for: firstDay) else { return nil }
                comps.day = dayRange.upperBound - 1
                comps.hour = 23
                comps.minute = 59
                comps.second = 0
                return calendar.date(from: comps)
            }

            if cleaned.range(of: #"(?<![次下])(?:本月底前|本月底截止|当月底前|本月有效|当月有效|至月底|截至月底|截止月底|至本月底|截至本月底)"#, options: .regularExpression) != nil {
                let y = calendar.component(.year, from: anchorDate)
                let m = calendar.component(.month, from: anchorDate)
                return endOfMonth(year: y, month: m)
            }

            if let monthRegex = try? NSRegularExpression(
                pattern: #"(?:(20\d{2})\s*年\s*)?(1[0-2]|0?[1-9])\s*月(?![\d日号])(?:消费|活动|刷卡|满|达标|月月刷|使用|累计|期间|专享|立减|返现)"#
            ) {
                let anchorYear = calendar.component(.year, from: anchorDate)
                let anchorMonth = calendar.component(.month, from: anchorDate)
                var uniqueMonths: Set<String> = []
                var resolvedPair: (year: Int, month: Int)?
                for match in monthRegex.matches(in: cleaned, range: nsRange) {
                    guard let mr = Range(match.range(at: 2), in: cleaned),
                          let month = Int(cleaned[mr]),
                          (1...12).contains(month) else { continue }
                    let year: Int
                    if match.range(at: 1).location != NSNotFound,
                       let yr = Range(match.range(at: 1), in: cleaned),
                       let explicitYear = Int(cleaned[yr]) {
                        year = explicitYear
                    } else if month < anchorMonth - 1 {
                        year = anchorYear + 1
                    } else {
                        year = anchorYear
                    }
                    let key = String(format: "%04d-%02d", year, month)
                    uniqueMonths.insert(key)
                    resolvedPair = (year, month)
                }
                if uniqueMonths.count == 1, let pair = resolvedPair {
                    return endOfMonth(year: pair.year, month: pair.month)
                }
            }
        }

        return nil
    }
}
