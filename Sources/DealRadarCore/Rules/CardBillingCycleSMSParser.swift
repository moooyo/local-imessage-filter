import Foundation
import GRDB

/// Parsed billing-cycle observation extracted deterministically from an official bank SMS.
public struct ParsedCardBillingSMS: Equatable, Hashable, Sendable {
    public let last4: String
    public let issuerKey: String?
    public let statementDay: Int?
    public let dueMonth: Int?
    public let dueDay: Int?
    /// Exact resolved due date when determinable from SMS text + `receivedAt`.
    public let resolvedDueDate: CivilDate?
    /// Only a stated recurring schedule can replace a configured rule.
    public let specifiesStatementRule: Bool
    public let specifiesDueRule: Bool

    public init(
        last4: String,
        issuerKey: String?,
        statementDay: Int?,
        dueMonth: Int?,
        dueDay: Int?,
        resolvedDueDate: CivilDate?,
        specifiesStatementRule: Bool = false,
        specifiesDueRule: Bool = false
    ) {
        self.last4 = last4
        self.issuerKey = issuerKey
        self.statementDay = statementDay
        self.dueMonth = dueMonth
        self.dueDay = dueDay
        self.resolvedDueDate = resolvedDueDate
        self.specifiesStatementRule = specifiesStatementRule
        self.specifiesDueRule = specifiesDueRule
    }
}

/// Outcome of automatically syncing a card's monthly billing cycle from an official bank SMS.
public struct CardBillingSMSSyncOutcome: Equatable, Sendable {
    public let holdingId: String
    public let holdingName: String
    public let updatedCycle: CardBillingCycle
}

/// Detailed report of a billing-cycle SMS sync pass, distinguishing visible schedule changes from
/// silent watermark-only confirmations persisted to SQLite.
public struct CardBillingSMSSyncReport: Equatable, Sendable {
    public let visibleChanges: [CardBillingSMSSyncOutcome]
    public let persistedHoldingIds: [String]

    public var didPersistAnyHolding: Bool {
        !persistedHoldingIds.isEmpty
    }
}

/// Zero-AI deterministic parser that extracts exact credit-card statement days and repayment due dates
/// from official personal bank SMS (`SourceRecord.kind == .messages`) and updates matching cards in `WalletRepository`
/// whenever dates are newly discovered or have changed.
public enum CardBillingCycleSMSParser {
    private static let excludedKeywords: [String] = [
        "归还个贷", "个人贷款", "贷款于", "贷款，", "本息金额",
        "首期还款日", "首期到期还款日", "分期付款成功",
        "账单分期", "现金分期", "消费分期", "分期还款",
        "借记卡", "储蓄卡", "验证码", "驗證碼",
        "账单查询服务", "开通账单查询", "已逾期"
    ]

    private static let requiredContextKeywords: [String] = [
        "账单", "帳單", "结单", "結單", "还款日", "還款日",
        "到期还款", "到期還款", "最后还款", "最後還款",
        "缴款到期", "繳款到期", "每月還款將會於", "每月还款将会于"
    ]

    private static let last4Regexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:尾[号號](?:[为為])?|卡末|結尾(?:號碼)?|结尾(?:号码)?|卡[号號][末后](?:4|四)位)\s*[:：]?\s*[（(]?\s*(\d{4})(?!\d|年)"#),
        try! NSRegularExpression(pattern: #"(?:信用卡|賬戶|账户|帳戶)\s*[（(]?\s*(?:尾[号號]|-)?\s*(\d{4})(?!\d|年)\s*[）)]?(?!\d|年)"#),
    ]

    /// e.g. `本期账单（9月5日—10月4日）`, `账单周期(2月25日-3月24日)`
    private static let statementRangeRegex = try! NSRegularExpression(
        pattern: #"(?:账单|帳單|结单|結單)[^。\n]{0,12}[（(]\s*(?:\d{2,4}[年./-])?\d{1,2}[月./-]\d{1,2}日?\s*[—–\-~至到]\s*(?:\d{2,4}[年./-])?\d{1,2}[月./-](\d{1,2})日?\s*[）)]"#
    )

    /// e.g. `账单日为每月15日`, `账单日：15日`, `账单日已调整为20日`, `结单日12月18日`, `账单日：2026-11-15`, `账单日11/15`
    private static let explicitStatementDayRegex = try! NSRegularExpression(
        pattern: #"(?:账单日|帳單日|结单日|結單日)(?:已)?(?:[为為是]|调整[为為]|变更[为為]|變更[为為]|改[为為])?\s*[:：]?\s*(?:每月)?\s*(?:(?:\d{2,4}[年./-])?(\d{1,2})[./-](\d{1,2})(?!\d|元)[日号號]?|(?:(?:\d{2,4}年)?(\d{1,2})月)?(\d{1,2})[日号號])"#
    )

    /// e.g. `到期还款日为10月17日`, `到期还款日：11月15日`, `最后还款日12月15日`, `还款日05月07日`, `还款日已改为每月25日`, `还款日为次月3日`
    private static let explicitDueDateRegex = try! NSRegularExpression(
        pattern: #"(?:到期[还還]款日|最[后後][还還]款日|[还還]款日|[缴繳]款到期日)(?:已)?(?:[为為是]|调整[为為]|变更[为為]|變更[为為]|改[为為])?\s*[:：]?\s*(?:每月|次月|下月)?\s*(?:(?:(\d{2,4})[年./-])?(\d{1,2})[月./-])?(\d{1,2})[日号號]"#
    )

    /// e.g. `最后还款日为2026-11-19`, `到期还款日11/19`, `到期还款日：2026.11.19`
    private static let explicitNumericDueDateRegex = try! NSRegularExpression(
        pattern: #"(?:到期[还還]款日|最[后後][还還]款日|[还還]款日|[缴繳]款到期日)(?:已)?(?:[为為是]|调整[为為]|变更[为為]|變更[为為]|改[为為])?\s*[:：]?\s*(?:(\d{2,4})[./-])?(\d{1,2})[./-](\d{1,2})(?!\d|元)[日号號]?"#
    )

    /// e.g. `12月15日是您尾号9234信用卡到期还款日`, `2026-11-19是您尾号9234信用卡到期还款日`
    private static let leadingDueDateRegex = try! NSRegularExpression(
        pattern: #"(?:(\d{2,4})[年./-])?(\d{1,2})[月./-](\d{1,2})[日号號]?\s*是您[^。\n]{0,20}(?:到期[还還]款日|最[后後][还還]款日|[还還]款日)"#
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
        let (statementDay, statementRule) = extractStatementDay(from: text)
        let (dueMonth, dueDay, resolvedDueDate, dueRule) = extractDueDate(
            from: text, receivedCivil: receivedCivil, statementRule: statementRule
        )

        guard statementDay != nil || dueDay != nil else {
            return nil
        }
        return ParsedCardBillingSMS(
            last4: last4,
            issuerKey: issuerKey,
            statementDay: statementDay,
            dueMonth: dueMonth,
            dueDay: dueDay,
            resolvedDueDate: resolvedDueDate,
            specifiesStatementRule: statementRule,
            specifiesDueRule: dueRule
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
        try syncHoldingsReport(from: sources, walletRepository: walletRepository, now: now).visibleChanges
    }

    /// Scans a batch of sources chronologically, returning both visible schedule changes and all holding IDs
    /// whose rows were persisted (including silent watermark-only confirmations).
    public static func syncHoldingsReport(
        from sources: [SourceRecord],
        walletRepository: WalletRepository,
        now: String = ISO8601Timestamp.string()
    ) throws -> CardBillingSMSSyncReport {
        let smsSources = sources
            .filter { $0.kind == .messages }
            .sorted { FieldClock.key($0.receivedAt) < FieldClock.key($1.receivedAt) }
        guard !smsSources.isEmpty else {
            return CardBillingSMSSyncReport(visibleChanges: [], persistedHoldingIds: [])
        }

        let observations = smsSources.compactMap { source in
            parse(source).map { (source.receivedAt, $0) }
        }
        guard !observations.isEmpty else {
            return CardBillingSMSSyncReport(visibleChanges: [], persistedHoldingIds: [])
        }

        // Capture and background processing may see the same card concurrently. Match, compare the
        // watermark and persist against the same snapshot, including any user edits made since parsing.
        return try walletRepository.db.write { db in
            var holdings = try HoldingRecord.filter(Column("active") == true).fetchAll(db)
            var outcomes: [CardBillingSMSSyncOutcome] = []
            var persistedIds: [String] = []
            var seenPersisted = Set<String>()
            for (receivedAt, observation) in observations {
                guard let index = matchCardIndex(for: observation, in: holdings) else { continue }
                let previous = holdings[index].billingCycle
                guard let cycle = mergedBillingCycle(
                    existing: previous, observation: observation, sourceReceivedAt: receivedAt
                ) else { continue }
                holdings[index].billingCycle = cycle
                holdings[index].updatedAt = now
                try holdings[index].update(db)
                if seenPersisted.insert(holdings[index].id).inserted {
                    persistedIds.append(holdings[index].id)
                }

                // Persist confirmations without reporting them as schedule changes to the UI.
                if let previous, previous.statementDay == cycle.statementDay, previous.dueRule == cycle.dueRule,
                   previous.paidForDueDate == cycle.paidForDueDate,
                   let day = ISO8601Timestamp.civilDate(from: receivedAt),
                   previous.currentDueDate(asOf: day) == cycle.currentDueDate(asOf: day) { continue }
                outcomes.append(CardBillingSMSSyncOutcome(
                    holdingId: holdings[index].id, holdingName: holdings[index].name, updatedCycle: cycle
                ))
            }
            return CardBillingSMSSyncReport(visibleChanges: outcomes, persistedHoldingIds: persistedIds)
        }
    }

    /// A newer confirmation advances the watermark even if the due date is unchanged.
    public static func mergedBillingCycle(
        existing: CardBillingCycle?,
        observation: ParsedCardBillingSMS,
        sourceReceivedAt: String
    ) -> CardBillingCycle? {
        if let prevSync = existing?.lastSyncedSourceAt,
           FieldClock.key(sourceReceivedAt) <= FieldClock.key(prevSync) { return nil }

        var next = existing ?? CardBillingCycle()
        if let day = observation.statementDay, next.statementDay == nil || observation.specifiesStatementRule {
            next.statementDay = day
        }
        // Even the first dated bill is not evidence that every month falls on that day.
        if let day = observation.dueDay, observation.specifiesDueRule {
            next.dueRule = .fixedDay(day)
            next.observedDueDate = nil
        }
        if let due = observation.resolvedDueDate {
            // Do not regress an observed due date backward to an older bill date.
            if let cur = next.observedDueDate, due < cur {
                // Keep the newer observed due date intact.
            } else {
                next.applyObservedDueDate(due)
            }
        }
        next.lastSyncedSourceAt = sourceReceivedAt
        return next
    }

    // MARK: - Private Helpers

    private static func matchCardIndex(for obs: ParsedCardBillingSMS, in holdings: [HoldingRecord]) -> Int? {
        let candidates = holdings.indices.filter { idx in
            let h = holdings[idx]
            guard h.active, h.kind == .card,
                  h.cardType == .credit || h.cardType == nil,
                  h.last4 == obs.last4 else { return false }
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
        if let sender = senderId?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
            if let matched = IssuerRegistry.matchSenderShortcode(sender), matched.domain == .bank {
                return matched.key
            }
            let digits = sender.filter(\.isNumber)
            if digits.hasPrefix("86"),
               let matched = IssuerRegistry.matchSenderShortcode(String(digits.dropFirst(2))),
               matched.domain == .bank {
                return matched.key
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

    private static func describesSchedule(_ clause: String) -> Bool {
        ["每月", "调整", "变更", "變更", "改为", "改為"].contains(where: clause.contains)
    }

    private static func extractStatementDay(from text: String) -> (day: Int?, recurring: Bool) {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        if let m = explicitStatementDayRegex.firstMatch(in: text, range: full) {
            if m.range(at: 2).location != NSNotFound {
                let month = Int(ns.substring(with: m.range(at: 1)))
                if let month, (1...12).contains(month),
                   let day = Int(ns.substring(with: m.range(at: 2))), (1...31).contains(day) {
                    return (day, describesSchedule(ns.substring(with: m.range)))
                }
            } else if m.range(at: 4).location != NSNotFound {
                let monthOK = m.range(at: 3).location == NSNotFound
                    || (Int(ns.substring(with: m.range(at: 3))).map { (1...12).contains($0) } ?? false)
                if monthOK, let day = Int(ns.substring(with: m.range(at: 4))), (1...31).contains(day) {
                    return (day, describesSchedule(ns.substring(with: m.range)))
                }
            }
        }
        if let m = statementRangeRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(day) {
            return (day, false)
        }
        return (nil, false)
    }

    private static func extractDueDate(
        from text: String, receivedCivil: CivilDate?, statementRule: Bool
    ) -> (month: Int?, day: Int?, resolved: CivilDate?, recurring: Bool) {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        let candidateMatches = [explicitDueDateRegex, explicitNumericDueDateRegex, leadingDueDateRegex]
            .compactMap { $0.firstMatch(in: text, range: full) }
            .sorted { $0.range.location < $1.range.location }
        for m in candidateMatches {
            guard m.range(at: 3).location != NSNotFound,
                  let day = Int(ns.substring(with: m.range(at: 3))), (1...31).contains(day) else {
                continue
            }
            if m.range(at: 2).location != NSNotFound {
                let year = m.range(at: 1).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 1)))
                if let month = Int(ns.substring(with: m.range(at: 2))),
                   let due = resolveCivilDate(year: year, month: month, day: day, near: receivedCivil) {
                    return (month, day, due, false)
                }
            } else {
                let clause = ns.substring(with: m.range)
                let followingMonth = clause.contains("次月") || clause.contains("下月")
                if describesSchedule(clause) || (statementRule && followingMonth) {
                    return (nil, day, nil, true)
                }
                if followingMonth, let ref = receivedCivil {
                    let month = ref.month % 12 + 1
                    if let due = resolveCivilDate(year: nil, month: month, day: day, near: ref) {
                        return (month, day, due, false)
                    }
                }
            }
        }
        if let receivedCivil,
           let m = relativeDueDaysRegex.firstMatch(in: text, range: full),
           let offset = Int(ns.substring(with: m.range(at: 1))), (1...35).contains(offset) {
            let due = receivedCivil.addingDays(offset)
            return (due.month, due.day, due, false)
        }
        return (nil, nil, nil, false)
    }

    private static func resolveCivilDate(year: Int?, month: Int, day: Int, near ref: CivilDate?) -> CivilDate? {
        guard (1...12).contains(month) else { return nil }
        let resolvedYear: Int
        if let year {
            resolvedYear = year < 100 ? year + 2000 : year
        } else if let ref {
            // E.g. a December statement with January repayment.
            let delta = month - ref.month
            resolvedYear = ref.year + (delta <= -6 ? 1 : delta >= 6 ? -1 : 0)
        } else {
            return nil
        }
        let due = CivilDate(year: resolvedYear, month: month, day: day)
        guard let instant = due.date(), ISO8601Timestamp.civilDate(from: instant) == due else { return nil }
        return due
    }
}
