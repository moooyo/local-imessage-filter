import Foundation

/// Deterministic (<1ms) local extractor for airline frequent-flyer SMS notifications
/// (flight mileage credits, redemption deductions, balance summaries, and mileage expiry alerts)
/// AND structured WebView / App screenshot text/JSON mileage snapshots.
public enum AirlineMileageSMSExtractor {

    /// Parses an incoming official airline SMS into a `ParsedMileageSnapshot` if it reports
    /// a flight credit, redemption deduction, current balance, or upcoming mileage expiration.
    /// Returns `nil` for non-airline messages, OTPs, flight-status alerts, or promotional ads without mileage figures.
    public static func extractFromSMS(
        sender: String,
        text: String,
        receivedAt: Date = Date()
    ) -> ParsedMileageSnapshot? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Reject OTPs / verification codes immediately.
        if trimmed.range(of: #"(验证码|动态码|校验码|动态密码|OTP)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return nil
        }

        // Must be grounded to a known airline via official SMS shortcode OR explicit airline/program mention.
        let hints = IssuerRegistry.extractGroundingHints(sender: sender, text: trimmed, ocrText: "")
        guard let airlineIssuer = resolveAirlineIssuer(hints: hints, text: trimmed) else {
            return nil
        }

        // Must mention mileage / frequent flyer points cues.
        let hasMileageCue = trimmed.range(
            of: #"(里程|公里|积分|里数|凤凰知音|东方万里行|明珠|金鹏|白鹭|亚洲万里通)"#,
            options: .regularExpression
        ) != nil
        guard hasMileageCue else { return nil }

        // Reject pure promotional campaigns ("报名并乘坐满3次额外赠送3000积分" -> belongs to Deal campaigns, NOT already-posted balance).
        let isFutureCampaignAd = trimmed.range(
            of: #"(报名|挑战赛|即日起至|活动期间|累计[^\n]{0,10}满\s*\d|飞满\s*\d|满\s*\d+\s*次[^\n]{0,10}(赠|送))"#,
            options: .regularExpression
        ) != nil
        let isAlreadyPostedOrExpiry = trimmed.range(
            of: #"(已入账|已到账|已累积|已为您累积|已扣减|已扣除|当前可用|可用里程|可用积分|账户余额|里程余额|积分余额|即将到期|将于[^\n]{0,20}(到期|过期|失效|清零))"#,
            options: .regularExpression
        ) != nil
        if isFutureCampaignAd && !isAlreadyPostedOrExpiry {
            return nil
        }
        guard isAlreadyPostedOrExpiry else { return nil }

        var snapshot = parseTextSnapshot(trimmed, defaultIssuer: airlineIssuer, referenceDate: receivedAt)
        snapshot.issuerName = airlineIssuer
        if snapshot.programName == nil {
            snapshot.programName = AirlineMileageCatalog.preset(for: airlineIssuer)?.programName
        }
        return snapshot.hasUsefulData ? snapshot : nil
    }

    /// Parses arbitrary mileage page text (from macOS WebView `document.body.innerText`, Vision OCR,
    /// or SMS) and optional intercepted JSON blobs into a unified `ParsedMileageSnapshot`.
    public static func parseTextSnapshot(
        _ rawText: String,
        interceptedJSONBlobs: [String] = [],
        defaultIssuer: String? = nil,
        referenceDate: Date = Date()
    ) -> ParsedMileageSnapshot {
        var balance: Double?
        var delta: Double?
        var qualifyingSegments: Double?
        var qualifyingMiles: Double?
        var batches: [ParsedMileageExpiryBatch] = []
        var tierName: String?
        var memberMasked: String?

        // 1. Try structured JSON payloads captured from WebView XHR/Fetch first (highest accuracy).
        var balancePriority = 0
        for blob in interceptedJSONBlobs {
            let unwrapped = unwrapJSONP(blob)
            if let jsonData = unwrapped.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: jsonData) {
                extractFromJSONObject(
                    obj,
                    balance: &balance,
                    balancePriority: &balancePriority,
                    qualifyingSegments: &qualifyingSegments,
                    qualifyingMiles: &qualifyingMiles,
                    batches: &batches,
                    tierName: &tierName,
                    memberMasked: &memberMasked,
                    referenceDate: referenceDate
                )
            }
        }

        // 2. Parse visible text deterministically (fills missing fields or parses SMS/OCR directly).
        let text = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

        if balance == nil {
            balance = extractBalance(from: text, nsRange: nsRange)
        }
        if delta == nil {
            delta = extractDelta(from: text, nsRange: nsRange)
        }
        if qualifyingSegments == nil {
            qualifyingSegments = extractQualifyingSegments(from: text, nsRange: nsRange)
        }
        if qualifyingMiles == nil {
            qualifyingMiles = extractQualifyingMiles(from: text, nsRange: nsRange)
        }
        let textBatches = extractExpiryBatches(from: text, nsRange: nsRange, referenceDate: referenceDate)
        if !textBatches.isEmpty {
            batches = mergeBatches(batches, textBatches)
        }
        if tierName == nil {
            tierName = extractTierName(from: text, nsRange: nsRange)
        }
        if memberMasked == nil {
            memberMasked = extractMaskedMemberNumber(from: text, nsRange: nsRange)
        }

        let resolvedIssuer = defaultIssuer ?? resolveAirlineIssuer(
            hints: IssuerRegistry.extractGroundingHints(sender: "", text: text, ocrText: ""),
            text: text
        )

        var summaryParts: [String] = []
        if let balance {
            summaryParts.append("余额 \(Int(balance.rounded()))")
        }
        if let delta {
            let sign = delta >= 0 ? "+" : "-"
            summaryParts.append("\(sign)\(Int(abs(delta).rounded()))")
        }
        if let qualifyingSegments {
            let segStr = abs(qualifyingSegments.rounded() - qualifyingSegments) < 0.05
                ? "\(Int(qualifyingSegments.rounded()))"
                : String(format: "%.1f", qualifyingSegments)
            summaryParts.append("\(segStr) 航段")
        }
        if !batches.isEmpty {
            summaryParts.append("\(batches.count) 批到期明细")
        }

        return ParsedMileageSnapshot(
            issuerName: resolvedIssuer,
            programName: resolvedIssuer.flatMap { AirlineMileageCatalog.preset(for: $0)?.programName },
            tierName: tierName,
            memberNumberMasked: memberMasked,
            availableBalance: balance,
            signedDelta: delta,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: batches,
            summaryNote: summaryParts.joined(separator: " · ")
        )
    }

    // MARK: - Private Deterministic Parsers

    private static func resolveAirlineIssuer(hints: MessageGroundingHints, text: String) -> String? {
        if let senderIssuer = hints.senderIssuer, senderIssuer.domain == .airline {
            return senderIssuer.canonicalName
        }
        for sig in hints.bracketSignatures {
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: sig), known.domain == .airline {
                return known.canonicalName
            }
        }
        let programMap: [(cue: String, issuer: String)] = [
            ("凤凰知音", "中国国航"),
            ("国航", "中国国航"),
            ("东方万里行", "中国东方航空"),
            ("东航", "中国东方航空"),
            ("明珠俱乐部", "中国南方航空"),
            ("明珠会员", "中国南方航空"),
            ("南航", "中国南方航空"),
            ("吉祥航空", "吉祥航空"),
            ("如意俱乐部", "吉祥航空"),
            ("金鹏俱乐部", "海南航空"),
            ("金鹏会员", "海南航空"),
            ("海航", "海南航空"),
            ("白鹭俱乐部", "厦门航空"),
            ("白鹭会员", "厦门航空"),
            ("厦航", "厦门航空"),
            ("亚洲万里通", "国泰航空"),
            ("国泰", "国泰航空"),
            ("全日空", "全日空")
        ]
        for pair in programMap where text.contains(pair.cue) {
            return pair.issuer
        }
        return nil
    }

    private static func extractBalance(from text: String, nsRange: NSRange) -> Double? {
        let patterns = [
            #"(?:当前可用|可用里程|可用积分|可用里数|有效里程|有效积分|当前里程|当前积分|里程余额|积分余额|账户里程|账户积分|可用消费积分|消费积分余额|总里程|总积分)[：:\s]*(?:为)?\s*(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数|点|分)?"#,
            #"(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)\s*(?:可用|有效)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            if let match = regex.firstMatch(in: text, range: nsRange),
               let r = Range(match.range(at: 1), in: text) {
                let raw = String(text[r]).replacingOccurrences(of: ",", with: "")
                if let val = Double(raw), val.isFinite, val >= 0, val <= 100_000_000 {
                    return val
                }
            }
        }
        return nil
    }

    private static func extractDelta(from text: String, nsRange: NSRange) -> Double? {
        // Deductions (redemptions / expirations): verb-before-amount OR amount-before-verb.
        // Require explicit past-tense/completed phrasing ("已使用"/"本次使用") so expiry advice like
        // "您可使用3,800公里兑换机票" never records a false debit.
        let debitPatterns = [
            #"(?:已扣减|已扣除|兑换消耗|消耗|扣减|扣除|已使用|本次使用)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)"#,
            #"(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)\s*(?:已扣减|已扣除|已消耗)"#
        ]
        for pattern in debitPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: nsRange),
               let r = Range(match.range(at: 1), in: text),
               let val = Double(String(text[r]).replacingOccurrences(of: ",", with: "")),
               val > 0, val <= 10_000_000 {
                return -val
            }
        }

        // Credits (flight / partner / credit card transfers): verb-before-amount OR amount-before-verb.
        let creditPatterns = [
            #"(?:累积|累计入账|入账|到账|新增|获赠|奖励|发放)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)(?:[^\n]{0,12}(?:已入账|已到账|里程|积分))?"#,
            #"(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)\s*(?:已入账|已到账|已累积|已发放)"#
        ]
        for pattern in creditPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: nsRange),
               let r = Range(match.range(at: 1), in: text),
               let val = Double(String(text[r]).replacingOccurrences(of: ",", with: "")),
               val > 0, val <= 10_000_000 {
                return val
            }
        }
        return nil
    }

    private static func extractExpiryBatches(
        from text: String,
        nsRange: NSRange,
        referenceDate: Date
    ) -> [ParsedMileageExpiryBatch] {
        var found: [ParsedMileageExpiryBatch] = []

        // Pattern A: "<miles> <unit> 将于/将在 <YYYY-MM-DD / YYYY年M月D日 / YYYY年M月> 到期/过期/失效/清零"
        // Require an explicit mileage unit so card years ("2026年白金卡将于...") or last-4 digits ("尾号8848金卡将于...") are never captured.
        let patternA = #"(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数|点)[^\n，,。；;]{0,14}(?:将于|将在|于)\s*(\d{4}[-/\.]\d{1,2}(?:[-/\.]\d{1,2})?|\d{4}年\d{1,2}月(?:\d{1,2}[日号])?)\s*(?:前|底)?\s*(?:到期|过期|失效|清零)"#
        if let regexA = try? NSRegularExpression(pattern: patternA) {
            for match in regexA.matches(in: text, range: nsRange) {
                guard let milesR = Range(match.range(at: 1), in: text),
                      let dateR = Range(match.range(at: 2), in: text),
                      let miles = Double(String(text[milesR]).replacingOccurrences(of: ",", with: "")),
                      miles > 0, miles <= 100_000_000,
                      let date = parseExpiryDate(String(text[dateR]), referenceDate: referenceDate) else {
                    continue
                }
                found.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "自动提取到期批次"))
            }
        }

        // Pattern B (table / WebView rows): require an explicit expiry keyword so flight-credit dates
        // like "2026年3月15日 1,200公里已入账" never create false expiry batches.
        let patternB = #"(\d{4}[-/\.]\d{1,2}(?:[-/\.]\d{1,2})?|\d{4}年\d{1,2}月(?:\d{1,2}[日号])?)\s*(?:到期|过期|失效|清零)[：:\s\t|]{0,8}(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|里数)"#
        if let regexB = try? NSRegularExpression(pattern: patternB) {
            for match in regexB.matches(in: text, range: nsRange) {
                guard let dateR = Range(match.range(at: 1), in: text),
                      let milesR = Range(match.range(at: 2), in: text),
                      let miles = Double(String(text[milesR]).replacingOccurrences(of: ",", with: "")),
                      miles > 0, miles <= 100_000_000,
                      let date = parseExpiryDate(String(text[dateR]), referenceDate: referenceDate) else {
                    continue
                }
                found.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "自动提取到期批次"))
            }
        }

        return mergeBatches([], found)
    }

    private static func extractQualifyingSegments(from text: String, nsRange: NSRange) -> Double? {
        let patterns = [
            #"(?:定级航段|升级航段|当前航段|有效航段|本年(?:度)?航段|近12个(?:自然)?月(?:内)?定级航段(?:数)?|已飞航段|EQS)[：:\s]*(?:为)?\s*(\d+(?:\.\d+)?)\s*(?:个)?(?:航段|段|次)?"#,
            #"(\d+(?:\.\d+)?)\s*(?:个)?(?:定级航段|升级航段)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            if let match = regex.firstMatch(in: text, range: nsRange),
               let r = Range(match.range(at: 1), in: text),
               let val = Double(String(text[r])),
               val.isFinite, val >= 0, val <= 5000 {
                return val
            }
        }
        return nil
    }

    private static func extractQualifyingMiles(from text: String, nsRange: NSRange) -> Double? {
        let patterns = [
            #"(?:定级里程|升级里程|定级积分|定级点数|会籍积分|EQM|EQP)[：:\s]*(?:为)?\s*(\d[\d,]*(?:\.\d+)?)\s*(?:公里|里程|积分|点|分)?"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            if let match = regex.firstMatch(in: text, range: nsRange),
               let r = Range(match.range(at: 1), in: text),
               let val = Double(String(text[r]).replacingOccurrences(of: ",", with: "")),
               val.isFinite, val >= 0, val <= 100_000_000 {
                return val
            }
        }
        return nil
    }

    private static func extractTierName(from text: String, nsRange: NSRange) -> String? {
        let pattern = #"(终身白金卡|白金卡|黑金卡|金卡|银卡|普卡|翡翠卡|贵宾会员|尊享会员)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: nsRange),
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    private static func extractMaskedMemberNumber(from text: String, nsRange: NSRange) -> String? {
        let pattern = #"(?:卡号|会员号|知音卡号|万里行卡号|明珠卡号)[：:\s]*(?:[A-Z]{0,2}[\d\*]{4,14}(\d{4}))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: nsRange),
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return "****\(text[r])"
    }

    /// Strips an optional JSONP wrapper such as `callback({...});` into raw JSON text.
    public static func unwrapJSONP(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return trimmed
        }
        guard let openIdx = trimmed.firstIndex(of: "("),
              let closeIdx = trimmed.lastIndex(of: ")"),
              openIdx < closeIdx else {
            return trimmed
        }
        let prefix = trimmed[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        // Ensure prefix looks like a valid JS identifier / member access (e.g. `callback`, `jQuery123_456`).
        guard !prefix.isEmpty,
              prefix.range(of: #"^[A-Za-z_$][A-Za-z0-9_$.]*$"#, options: .regularExpression) != nil else {
            return trimmed
        }
        let inner = trimmed[trimmed.index(after: openIdx)..<closeIdx]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if inner.hasPrefix("{") || inner.hasPrefix("[") {
            return inner
        }
        return trimmed
    }

    private static func extractFromJSONObject(
        _ obj: Any,
        balance: inout Double?,
        balancePriority: inout Int,
        qualifyingSegments: inout Double?,
        qualifyingMiles: inout Double?,
        batches: inout [ParsedMileageExpiryBatch],
        tierName: inout String?,
        memberMasked: inout String?,
        referenceDate: Date
    ) {
        if let dict = obj as? [String: Any] {
            // Pre-scan for an explicit expiry date key so expiry batch rows (e.g. `{"expireDate": ..., "mileage": 4200}`
            // or `{"periodEndDate": ..., "expiringAmount": 3100}`) never pollute top-level `availableBalance`.
            var rowDate: Date?
            var rowMiles: Double?
            var isSummaryBalanceObject = false
            for (k, v) in dict {
                let lk = k.lowercased()
                let isMileageKey = lk.contains("mile") || lk.contains("point") || lk.contains("score")
                    || lk.contains("integral") || lk.contains("amount") || lk.contains("balance") || lk.contains("blance")
                let isExplicitExpiryDateKey = (
                    ((lk.contains("expire") || lk.contains("expiry") || lk.contains("invalid") || lk.contains("overdue") || lk.contains("failure"))
                        && !isMileageKey)
                    || lk == "periodenddate"
                    || lk == "pointexpirydate"
                    || lk == "duedate"
                ) && !lk.contains("tier") && !lk.contains("level") && !lk.contains("card")
                if isExplicitExpiryDateKey {
                    rowDate = rowDate ?? parseExpiryDate(fromValue: v, referenceDate: referenceDate)
                }
            }
            let hasExplicitExpiryDate = (rowDate != nil)

            for (k, v) in dict {
                let lk = k.lowercased()
                let isMileageKey = lk.contains("mile") || lk.contains("point") || lk.contains("score")
                    || lk.contains("integral") || lk.contains("amount") || lk.contains("balance") || lk.contains("blance")
                let isExplicitExpiryMilesKey = lk.contains("expire") || lk.contains("expiring")
                    || lk.contains("invalid") || lk.contains("overdue") || lk.contains("failure")
                let isNonSpendableBalanceKey = lk.contains("freeze") || lk.contains("frozen")
                    || lk.contains("cumul") || lk.contains("history") || lk.contains("lifetime")
                    || lk.contains("accrued") || lk.contains("qualif") || lk.contains("elite")
                    || lk.contains("upgrade") || lk.contains("tier") || lk.contains("level")
                    || lk.contains("eqm") || lk.contains("eqp") || lk.contains("eqs") || lk.contains("eqr")
                    || lk.contains("consume") && !lk.contains("remain")
                    || lk.contains("conumse") && !lk.contains("remain")
                    || lk.contains("redeem") || lk.contains("getpoint") || lk.contains("perpetual")
                    || lk.hasPrefix("um") || lk.hasPrefix("uc") || lk.hasPrefix("up")

                if isMileageKey {
                    if let n = numberValue(from: v), n >= 0, n <= 100_000_000 {
                        let candidatePriority: Int
                        if isExplicitExpiryMilesKey || isNonSpendableBalanceKey {
                            candidatePriority = 0
                        } else if lk.contains("avail") || lk.contains("usable") || lk.contains("useful")
                            || lk.contains("remain") || lk == "mileageblance" || lk == "mileagebalance"
                            || lk == "currentbalance" {
                            // Tier 3: explicit spendable/available balance fields.
                            candidatePriority = 3
                        } else if (lk.contains("valid") && !lk.contains("invalid")) || lk.contains("balance") || lk.contains("blance") {
                            // Tier 2: generic balance fields.
                            candidatePriority = 2
                        } else if !hasExplicitExpiryDate && (lk == "mileage" || lk == "points" || lk == "score") {
                            // Tier 1: bare mileage/points/score outside expiry rows.
                            candidatePriority = 1
                        } else if lk.contains("total") && !hasExplicitExpiryDate {
                            // Tier 1 (lowest): total balance only when no explicit available/usable balance exists.
                            candidatePriority = 1
                        } else {
                            candidatePriority = 0
                        }

                        if candidatePriority > 0 {
                            if candidatePriority >= 2 {
                                isSummaryBalanceObject = true
                            }
                            if candidatePriority > balancePriority || (candidatePriority == balancePriority && (balance == nil || n > (balance ?? 0))) {
                                balance = n
                                balancePriority = candidatePriority
                            }
                        }

                        // Prefer explicit `expireMileage` / `expiringAmount` / `invalidMileage` for batch amount,
                        // or generic `mileage`/`miles`/`points`/`amount` inside an expiry batch row.
                        if n > 0 && (candidatePriority < 2 || isExplicitExpiryMilesKey) && !isNonSpendableBalanceKey {
                            if rowMiles == nil || isExplicitExpiryMilesKey {
                                rowMiles = n
                            }
                        }

                        // Capture qualifying miles/points separately when explicitly labeled.
                        if qualifyingMiles == nil && !isExplicitExpiryMilesKey
                            && (lk.contains("qualif") || lk.contains("upgrade") || lk == "uppoint" || lk == "clubpoints" || lk == "statuspoints" || lk.contains("premiumpoint") || lk.contains("ratingpoint"))
                            && !lk.contains("segment") && !lk.contains("sector") && !lk.contains("percent") && !lk.contains("next") && !lk.contains("need") {
                            qualifyingMiles = n
                        }
                    }
                } else if qualifyingSegments == nil
                    && (lk.contains("segment") || lk.contains("sector") || lk == "ucpoint" || lk == "flightcount" || lk == "boardingcount")
                    && !lk.contains("next") && !lk.contains("need") && !lk.contains("target") && !lk.contains("levelup") && !lk.contains("prosegment") && !lk.contains("percent") {
                    if let n = numberValue(from: v), n >= 0, n <= 5000 {
                        qualifyingSegments = n
                    }
                } else if (lk.contains("tier") || lk.contains("level") || lk.contains("grade") || lk.contains("cardtype")) && tierName == nil {
                    if let s = v as? String, !s.isEmpty, s.count <= 16,
                       s.range(of: #"(卡|金|银|白金|普|vip|gold|silver|platinum)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                        tierName = s
                    }
                } else if (lk.contains("cardno") || lk.contains("memberno") || lk.contains("membernumber") || lk.contains("ffpno") || lk.contains("ffpcardno")) && memberMasked == nil {
                    if let s = v as? String {
                        let digits = s.filter(\.isNumber)
                        if digits.count >= 4 {
                            memberMasked = "****\(digits.suffix(4))"
                        }
                    }
                }
            }
            if let d = rowDate, let m = rowMiles, m > 0, !isSummaryBalanceObject {
                batches = mergeBatches(batches, [ParsedMileageExpiryBatch(expireDate: d, milesAmount: m, note: "官网接口抓取")])
            }
            for (_, v) in dict {
                extractFromJSONObject(
                    v,
                    balance: &balance,
                    balancePriority: &balancePriority,
                    qualifyingSegments: &qualifyingSegments,
                    qualifyingMiles: &qualifyingMiles,
                    batches: &batches,
                    tierName: &tierName,
                    memberMasked: &memberMasked,
                    referenceDate: referenceDate
                )
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                extractFromJSONObject(
                    item,
                    balance: &balance,
                    balancePriority: &balancePriority,
                    qualifyingSegments: &qualifyingSegments,
                    qualifyingMiles: &qualifyingMiles,
                    batches: &batches,
                    tierName: &tierName,
                    memberMasked: &memberMasked,
                    referenceDate: referenceDate
                )
            }
        }
    }

    private static func numberValue(from value: Any) -> Double? {
        if let n = value as? NSNumber {
            // Reject JSON booleans (`__NSCFBoolean`), which bridge to `NSNumber` as 0/1.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String {
            let cleaned = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(cleaned)
        }
        return nil
    }

    /// Parses an expiry date from an arbitrary JSON value (date string OR Unix epoch seconds / milliseconds).
    public static func parseExpiryDate(fromValue value: Any?, referenceDate: Date = Date()) -> Date? {
        guard let value else { return nil }
        if let s = value as? String {
            return parseExpiryDate(s, referenceDate: referenceDate)
        }
        if let n = numberValue(from: value) {
            return parseEpochExpiryDate(n)
        }
        return nil
    }

    private static func parseEpochExpiryDate(_ rawEpoch: Double) -> Date? {
        guard rawEpoch.isFinite else { return nil }
        let seconds: Double
        if rawEpoch >= 1_577_836_800_000 && rawEpoch <= 2_398_291_200_000 {
            // 13-digit Unix milliseconds between 2020-01-01 and 2045-12-31.
            seconds = rawEpoch / 1000.0
        } else if rawEpoch >= 1_577_836_800 && rawEpoch <= 2_398_291_200 {
            // 10-digit Unix seconds between 2020-01-01 and 2045-12-31.
            seconds = rawEpoch
        } else {
            return nil
        }
        let date = Date(timeIntervalSince1970: seconds)
        let cal = CampaignCalendar.isoCalendar()
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              (2020...2045).contains(y) else {
            return nil
        }
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 23, minute: 59, second: 59))
    }

    public static func parseExpiryDate(_ raw: String, referenceDate: Date = Date()) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cal = CampaignCalendar.isoCalendar()

        // Numeric Unix epoch encoded as a string (10-digit seconds or 13-digit milliseconds).
        if trimmed.allSatisfy(\.isNumber), (trimmed.count == 10 || trimmed.count == 13),
           let num = Double(trimmed),
           let epochDate = parseEpochExpiryDate(num) {
            return epochDate
        }

        // Compact 8-digit date: YYYYMMDD (e.g. "20261231").
        if trimmed.count == 8, trimmed.allSatisfy(\.isNumber) {
            let yStr = trimmed.prefix(4)
            let mStr = trimmed.dropFirst(4).prefix(2)
            let dStr = trimmed.suffix(2)
            if let y = Int(yStr), let mo = Int(mStr), let d = Int(dStr),
               (2020...2045).contains(y), (1...12).contains(mo), (1...31).contains(d),
               let date = validatedEndOfDay(year: y, month: mo, day: d, calendar: cal) {
                return date
            }
        }

        // Compact 6-digit year-month: YYYYMM (e.g. "202612") -> end of that month.
        if trimmed.count == 6, trimmed.allSatisfy(\.isNumber) {
            let yStr = trimmed.prefix(4)
            let mStr = trimmed.suffix(2)
            if let y = Int(yStr), let mo = Int(mStr),
               (2020...2045).contains(y), (1...12).contains(mo),
               let firstDay = cal.date(from: DateComponents(year: y, month: mo, day: 1)),
               let interval = cal.dateInterval(of: .month, for: firstDay) {
                return interval.end.addingTimeInterval(-1)
            }
        }

        // Full date with optional time/timezone suffix:
        // YYYY-MM-DD, YYYY/MM/DD, YYYY.MM.DD, YYYY-MM-DD HH:mm:ss, ISO-8601 (YYYY-MM-DDTHH:mm:ss.SSSZ), YYYY年M月D日
        let fullPatterns = [
            #"^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})(?:[T\s]\d{1,2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$"#,
            #"^(\d{4})年(\d{1,2})月(\d{1,2})[日号]?(?:\s*\d{1,2}:\d{2}(?::\d{2})?)?$"#
        ]
        for p in fullPatterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
               let yR = Range(m.range(at: 1), in: trimmed),
               let mR = Range(m.range(at: 2), in: trimmed),
               let dR = Range(m.range(at: 3), in: trimmed),
               let y = Int(trimmed[yR]), let mo = Int(trimmed[mR]), let d = Int(trimmed[dR]),
               (2020...2045).contains(y), (1...12).contains(mo), (1...31).contains(d),
               let date = validatedEndOfDay(year: y, month: mo, day: d, calendar: cal) {
                return date
            }
        }

        // Year-month only: YYYY-MM / YYYY年M月 -> end of that month
        let ymPatterns = [
            #"^(\d{4})[-/\.](\d{1,2})$"#,
            #"^(\d{4})年(\d{1,2})月$"#
        ]
        for p in ymPatterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
               let yR = Range(m.range(at: 1), in: trimmed),
               let mR = Range(m.range(at: 2), in: trimmed),
               let y = Int(trimmed[yR]), let mo = Int(trimmed[mR]),
               (2020...2045).contains(y), (1...12).contains(mo),
               let firstDay = cal.date(from: DateComponents(year: y, month: mo, day: 1)),
               let interval = cal.dateInterval(of: .month, for: firstDay) {
                return interval.end.addingTimeInterval(-1)
            }
        }
        return nil
    }

    private static func validatedEndOfDay(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 23, minute: 59, second: 59)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else {
            return nil
        }
        return date
    }

    private static func mergeBatches(
        _ lhs: [ParsedMileageExpiryBatch],
        _ rhs: [ParsedMileageExpiryBatch]
    ) -> [ParsedMileageExpiryBatch] {
        let cal = CampaignCalendar.isoCalendar()
        var byDayKey: [String: ParsedMileageExpiryBatch] = [:]
        for batch in lhs + rhs {
            let comps = cal.dateComponents([.year, .month, .day], from: batch.expireDate)
            let key = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            if let existing = byDayKey[key] {
                if batch.milesAmount > existing.milesAmount {
                    byDayKey[key] = batch
                }
            } else {
                byDayKey[key] = batch
            }
        }
        return byDayKey.values.sorted { $0.expireDate < $1.expireDate }
    }
}
