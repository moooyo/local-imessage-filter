import Foundation

/// Parsed billing-cycle observation extracted deterministically from an official bank SMS.
public struct ParsedCardBillingSMS: Equatable, Hashable, Sendable {
    public let last4: String
    public let issuerKey: String?
    public let statementDay: Int?
    public let dueMonth: Int?
    public let dueDay: Int?
    /// Exact resolved due date when determinable from SMS text + `receivedAt`.
    public let resolvedDueDate: CivilDate?

    public init(
        last4: String,
        issuerKey: String?,
        statementDay: Int?,
        dueMonth: Int?,
        dueDay: Int?,
        resolvedDueDate: CivilDate?
    ) {
        self.last4 = last4
        self.issuerKey = issuerKey
        self.statementDay = statementDay
        self.dueMonth = dueMonth
        self.dueDay = dueDay
        self.resolvedDueDate = resolvedDueDate
    }
}

/// Outcome of automatically syncing a card's monthly billing cycle from an official bank SMS.
public struct CardBillingSMSSyncOutcome: Equatable, Sendable {
    public let holdingId: String
    public let holdingName: String
    public let updatedCycle: CardBillingCycle
}

/// Zero-AI deterministic parser that extracts exact credit-card statement days and repayment due dates
/// from official personal bank SMS (`SourceRecord.kind == .messages`) and updates matching cards in `WalletRepository`
/// whenever dates are newly discovered or have changed.
public enum CardBillingCycleSMSParser {
    private static let excludedKeywords: [String] = [
        "归还个贷", "个人贷款", "贷款于", "贷款，", "本息金额",
        "首期还款日", "分期付款成功", "借记卡", "储蓄卡", "验证码", "驗證碼",
        "账单查询服务", "开通账单查询", "已逾期"
    ]

    private static let requiredContextKeywords: [String] = [
        "账单", "帳單", "结单", "結單", "还款日", "還款日",
        "到期还款", "到期還款", "最后还款", "最後還款",
        "缴款到期", "繳款到期", "每月還款將會於", "每月还款将会于"
    ]

    private static let shortcodeIssuerMap: [(suffix: String, key: String)] = [
        ("95555", "cmb"),
        ("95599", "abc"),
        ("95533", "ccb"),
        ("95558", "citic"),
        ("95508", "cgb"),
        ("95588", "icbc"),
        ("95561", "cib"),
        ("95566", "boc"),
        ("95559", "bocom"),
        ("95528", "spdb"),
        ("95511", "pingan"),
        ("95595", "ceb"),
        ("95568", "cmbc"),
        ("95577", "hxb"),
        ("95580", "psbc"),
    ]

    private static let last4Regexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:尾[号號](?:[为為])?|卡末|結尾(?:號碼)?|结尾(?:号码)?|卡[号號][末后](?:4|四)位)\s*[:：]?\s*(\d{4})(?!\d)"#),
        try! NSRegularExpression(pattern: #"(?:信用卡|賬戶|账户|帳戶)\s*[（(]?\s*(?:尾[号號]|-)?\s*(\d{4})\s*[）)]?(?!\d)"#),
    ]

    /// e.g. `本期账单（9月5日—10月4日）`, `账单周期(2月25日-3月24日)`
    private static let statementRangeRegex = try! NSRegularExpression(
        pattern: #"(?:账单|帳單|结单|結單)[^。\n]{0,12}[（(]\s*(?:\d{2,4}[年./-])?\d{1,2}[月./-]\d{1,2}日?\s*[—–\-~至到]\s*(?:\d{2,4}[年./-])?\d{1,2}[月./-](\d{1,2})日?\s*[）)]"#
    )

    /// e.g. `账单日为每月15日`, `账单日已调整为20日`, `结单日12月18日`
    private static let explicitStatementDayRegex = try! NSRegularExpression(
        pattern: #"(?:账单日|帳單日|结单日|結單日)(?:已)?(?:[为為是]|调整[为為]|变更[为為]|變更[为為]|改[为為])?(?:每月)?\s*(?:(?:\d{2,4}[年./-])?\d{1,2}[月./-])?(\d{1,2})[日号號]"#
    )

    /// e.g. `到期还款日为10月17日`, `最后还款日12月15日`, `还款日05月07日`, `还款日已改为每月25日`, `还款日为次月3日`
    private static let explicitDueDateRegex = try! NSRegularExpression(
        pattern: #"(?:到期[还還]款日|最[后後][还還]款日|[还還]款日|[缴繳]款到期日)(?:已)?(?:[为為是]|调整[为為]|变更[为為]|變更[为為]|改[为為])?(?:每月|次月|下月)?\s*(?:(?:\d{2,4}[年./-])?(\d{1,2})[月./-])?(\d{1,2})[日号號]"#
    )

    /// e.g. `12月15日是您尾号9234信用卡到期还款日`
    private static let leadingDueDateRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})[月./-](\d{1,2})[日号號]\s*是您[^。\n]{0,20}(?:到期[还還]款日|最[后後][还還]款日|[还還]款日)"#
    )

    /// e.g. `每月還款將會於7天後到期`
    private static let relativeDueDaysRegex = try! NSRegularExpression(
        pattern: #"每月(?:還款|还款)(?:將|将)?(?:會|会)?(?:於|于)\s*(\d{1,2})\s*天[後后]到期"#
    )

    private static let signatureBracketRegex = try! NSRegularExpression(
        pattern: #"【([^】]{2,20})】"#
    )

    /// Parses an official bank SMS (`kind == .messages`) for exact statement day and/or repayment due date.
    /// Returns `nil` for non-SMS sources, loans, installment notices, or SMS without a 4-digit card suffix and exact date.
    public static func parse(_ source: SourceRecord) -> ParsedCardBillingSMS? {
        guard source.kind == .messages else { return nil }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if excludedKeywords.contains(where: { text.contains($0) }) {
            return nil
        }
        guard requiredContextKeywords.contains(where: { text.contains($0) }) else {
            return nil
        }
        guard let last4 = extractLast4(from: text) else {
            return nil
        }

        let issuerKey = detectIssuerKey(text: text, senderId: source.senderId)
        let receivedCivil = ISO8601Timestamp.civilDate(from: source.receivedAt)
        let statementDay = extractStatementDay(from: text)
        let (dueMonth, dueDay, resolvedDueDate) = extractDueDate(from: text, receivedCivil: receivedCivil)

        guard statementDay != nil || dueDay != nil else {
            return nil
        }
        return ParsedCardBillingSMS(
            last4: last4,
            issuerKey: issuerKey,
            statementDay: statementDay,
            dueMonth: dueMonth,
            dueDay: dueDay,
            resolvedDueDate: resolvedDueDate
        )
    }

    /// Scans a batch of sources chronologically and automatically creates or updates matching card billing cycles
    /// in `WalletRepository`. Strictly idempotent and timestamp-ordered (`lastSyncedSourceAt`).
    @discardableResult
    public static func syncHoldings(
        from sources: [SourceRecord],
        walletRepository: WalletRepository,
        now: String = ISO8601Timestamp.string()
    ) throws -> [CardBillingSMSSyncOutcome] {
        let smsSources = sources
            .filter { $0.kind == .messages }
            .sorted { FieldClock.key($0.receivedAt) < FieldClock.key($1.receivedAt) }
        guard !smsSources.isEmpty else { return [] }

        var parsedPairs: [(SourceRecord, ParsedCardBillingSMS)] = []
        for src in smsSources {
            if let obs = parse(src) {
                parsedPairs.append((src, obs))
            }
        }
        guard !parsedPairs.isEmpty else { return [] }

        var holdings = try walletRepository.fetchHoldings(activeOnly: true)
        var outcomes: [CardBillingSMSSyncOutcome] = []

        for (source, obs) in parsedPairs {
            guard let idx = matchCardIndex(for: obs, in: holdings) else { continue }
            let existing = holdings[idx]
            guard let updatedCycle = mergedBillingCycle(
                existing: existing.billingCycle,
                observation: obs,
                sourceReceivedAt: source.receivedAt
            ) else {
                continue
            }
            var draft = existing
            draft.billingCycle = updatedCycle
            let saved = try walletRepository.saveHolding(draft, basedOn: existing, now: now)
            holdings[idx] = saved
            outcomes.append(
                CardBillingSMSSyncOutcome(
                    holdingId: saved.id,
                    holdingName: saved.name,
                    updatedCycle: updatedCycle
                )
            )
        }
        return outcomes
    }

    /// Computes an updated `CardBillingCycle` if the observation adds missing fields or changes existing dates.
    /// Returns `nil` when the SMS is older than `lastSyncedSourceAt` or produces no material change.
    public static func mergedBillingCycle(
        existing: CardBillingCycle?,
        observation: ParsedCardBillingSMS,
        sourceReceivedAt: String
    ) -> CardBillingCycle? {
        if let prevSync = existing?.lastSyncedSourceAt,
           FieldClock.key(sourceReceivedAt) < FieldClock.key(prevSync) {
            return nil
        }

        var next = existing ?? CardBillingCycle()
        var changed = false

        // 1. Update statement day when newly discovered or explicitly changed.
        if let newStDay = observation.statementDay, newStDay != next.statementDay {
            next.statementDay = newStDay
            changed = true
        }

        // 2. Update repayment due rule when newly discovered or changed beyond normal ±1 day month/holiday variance.
        if let observedDueDay = observation.dueDay {
            switch next.dueRule {
            case nil:
                next.dueRule = .fixedDay(observedDueDay)
                changed = true

            case .fixedDay(let oldDay):
                if observedDueDay != oldDay {
                    next.dueRule = .fixedDay(observedDueDay)
                    changed = true
                }

            case .daysAfterStatement(let oldOffset):
                // Preserve `.daysAfterStatement` when the observed due date matches statement + offset within ±1 day.
                if let stDay = next.statementDay, let observedFullDate = observation.resolvedDueDate {
                    let probe = CardBillingCycle(statementDay: stDay, dueRule: .daysAfterStatement(oldOffset))
                    let probeRef = observedFullDate.addingDays(-5)
                    if let expected = probe.currentDueDate(asOf: probeRef) {
                        let diff = abs(dayDistance(from: expected, to: observedFullDate))
                        if diff >= 2 {
                            // Genuine change in due rule!
                            if let computedOffset = inferStatementOffset(statementDay: stDay, dueDate: observedFullDate) {
                                next.dueRule = .daysAfterStatement(computedOffset)
                            } else {
                                next.dueRule = .fixedDay(observedDueDay)
                            }
                            changed = true
                        }
                    } else {
                        next.dueRule = .fixedDay(observedDueDay)
                        changed = true
                    }
                } else if observation.resolvedDueDate == nil {
                    // Explicit fixed-day rule change (e.g., "还款日已调整为每月20日")
                    next.dueRule = .fixedDay(observedDueDay)
                    changed = true
                }
            }
        }

        guard changed else { return nil }
        next.lastSyncedSourceAt = sourceReceivedAt
        return next
    }

    // MARK: - Private Helpers

    private static func matchCardIndex(for obs: ParsedCardBillingSMS, in holdings: [HoldingRecord]) -> Int? {
        let candidates = holdings.indices.filter { idx in
            let h = holdings[idx]
            guard h.active, h.kind == .card, h.last4 == obs.last4 else { return false }
            if let key = obs.issuerKey {
                return IssuerRegistry.canonicalKey(for: h.institution) == key
            }
            return true
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func extractLast4(from text: String) -> String? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        for regex in last4Regexes {
            if let match = regex.firstMatch(in: text, range: full),
               match.numberOfRanges >= 2,
               match.range(at: 1).location != NSNotFound {
                return ns.substring(with: match.range(at: 1))
            }
        }
        return nil
    }

    private static func detectIssuerKey(text: String, senderId: String?) -> String? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        for match in signatureBracketRegex.matches(in: text, range: full) {
            let sig = ns.substring(with: match.range(at: 1))
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: sig), known.domain == .bank {
                return known.key
            }
        }
        if let sender = senderId {
            let digits = sender.filter(\.isNumber)
            for item in shortcodeIssuerMap where digits.hasSuffix(item.suffix) {
                return item.key
            }
        }
        // Fallback: prefix scan for HK banks without Chinese brackets (e.g. `招商永隆銀行：...`, `滙豐：...`)
        let prefix = String(text.prefix(40))
        if prefix.contains("招商永隆") || prefix.contains("永隆銀行") || prefix.contains("永隆银行") {
            return "cmbwlb"
        }
        if prefix.contains("滙豐") || prefix.contains("匯豐") || prefix.contains("汇丰") || prefix.uppercased().contains("HSBC") {
            return "hsbc"
        }
        return nil
    }

    private static func extractStatementDay(from text: String) -> Int? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        if let m = statementRangeRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(day) {
            return day
        }
        if let m = explicitStatementDayRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(day) {
            return day
        }
        return nil
    }

    private static func extractDueDate(
        from text: String,
        receivedCivil: CivilDate?
    ) -> (month: Int?, day: Int?, resolved: CivilDate?) {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let m = explicitDueDateRegex.firstMatch(in: text, range: full) {
            let monthVal: Int? = m.range(at: 1).location != NSNotFound
                ? Int(ns.substring(with: m.range(at: 1)))
                : nil
            let dayVal = Int(ns.substring(with: m.range(at: 2)))
            if let dayVal, (1...31).contains(dayVal) {
                let validMonth = monthVal.flatMap { (1...12).contains($0) ? $0 : nil }
                let resolved = validMonth.flatMap { resolveCivilDate(month: $0, day: dayVal, near: receivedCivil) }
                return (validMonth, dayVal, resolved)
            }
        }

        if let m = leadingDueDateRegex.firstMatch(in: text, range: full),
           let monthVal = Int(ns.substring(with: m.range(at: 1))), (1...12).contains(monthVal),
           let dayVal = Int(ns.substring(with: m.range(at: 2))), (1...31).contains(dayVal) {
            let resolved = resolveCivilDate(month: monthVal, day: dayVal, near: receivedCivil)
            return (monthVal, dayVal, resolved)
        }

        if let receivedCivil,
           let m = relativeDueDaysRegex.firstMatch(in: text, range: full),
           let offset = Int(ns.substring(with: m.range(at: 1))), (1...35).contains(offset) {
            let due = receivedCivil.addingDays(offset)
            return (due.month, due.day, due)
        }

        return (nil, nil, nil)
    }

    private static func resolveCivilDate(month: Int, day: Int, near ref: CivilDate?) -> CivilDate? {
        guard let ref else { return nil }
        var year = ref.year
        // Handle Dec statement with Jan due date (e.g., Dec 18 -> Jan 4 next year).
        if month < ref.month && (ref.month - month) >= 6 {
            year += 1
        } else if month > ref.month && (month - ref.month) >= 6 {
            year -= 1
        }
        return CivilDate(year: year, month: month, day: min(day, daysInMonth(year: year, month: month)))
    }

    private static func inferStatementOffset(statementDay: Int, dueDate: CivilDate) -> Int? {
        for delta in [-1, 0] {
            let total = dueDate.year * 12 + (dueDate.month - 1) + delta
            let sy = Int(floor(Double(total) / 12.0))
            let sm = total - sy * 12 + 1
            let st = CivilDate(year: sy, month: sm, day: min(statementDay, daysInMonth(year: sy, month: sm)))
            let diff = dayDistance(from: st, to: dueDate)
            if (10...35).contains(diff) {
                return diff
            }
        }
        return nil
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let d = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = cal.range(of: .day, in: .month, for: d) else { return 28 }
        return range.count
    }

    private static func dayDistance(from start: CivilDate, to end: CivilDate) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let d1 = cal.date(from: DateComponents(year: start.year, month: start.month, day: start.day)),
              let d2 = cal.date(from: DateComponents(year: end.year, month: end.month, day: end.day)) else {
            return 0
        }
        return cal.dateComponents([.day], from: d1, to: d2).day ?? 0
    }
}
