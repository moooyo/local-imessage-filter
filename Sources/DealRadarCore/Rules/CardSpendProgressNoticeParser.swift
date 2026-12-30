import Foundation

/// Deterministic bank spend/refund observation parsed from a personal SMS (`messages`)
/// or official bank WeChat notification (`wx_official`) with zero AI cost.
public struct ParsedCardSpendNotice: Equatable, Hashable, Sendable {
    public enum Direction: String, Codable, Hashable, Sendable {
        case spend
        case refund
    }

    public let last4: String
    public let issuerKey: String?
    public let direction: Direction
    /// Positive amount at fixed `scale = 2` (hundredths).
    public let amountMinorUnits: Int64
    public let currency: MeasureUnit
    public let merchantLabel: String?
    public let occurredDay: CivilDate
    public let occurredTimestamp: String
    public let hasExactTimeOfDay: Bool

    public init(
        last4: String,
        issuerKey: String?,
        direction: Direction,
        amountMinorUnits: Int64,
        currency: MeasureUnit,
        merchantLabel: String?,
        occurredDay: CivilDate,
        occurredTimestamp: String,
        hasExactTimeOfDay: Bool
    ) {
        self.last4 = last4
        self.issuerKey = issuerKey
        self.direction = direction
        self.amountMinorUnits = amountMinorUnits
        self.currency = currency
        self.merchantLabel = merchantLabel
        self.occurredDay = occurredDay
        self.occurredTimestamp = occurredTimestamp
        self.hasExactTimeOfDay = hasExactTimeOfDay
    }

    public var signedAmountMinorUnits: Int64 {
        direction == .refund ? -amountMinorUnits : amountMinorUnits
    }
}

/// Zero-AI deterministic parser and participation progress syncer for personal bank spend & refund notices
/// (`messages` and `wx_official`). Matches active card-scoped tracked spend tasks by card `last4` + currency
/// (`1A` / `2A`), deduplicates cross-channel (`messages` <-> `wx_official`) notifications for the same transaction,
/// and atomically synchronizes linked rolling-expiry points batches (`3A`).
public enum CardSpendProgressNoticeParser {
    private static let excludedMarkers: [String] = [
        "mp.weixin.qq.com",
        "验证码", "驗證碼", "动态码", "校验码", "动态密码", "确认码", "授权码",
        "拒收请回复", "退订请回复", "拒收回复", "诚邀您参与", "点击报名", "先到先得", "限时优惠", "名额有限",
        "账单分期", "现金分期", "分期利息", "分期还款", "可申请办理", "最低还款", "临时额度", "临额调整", "可临时提额", "预授信",
        "本期账单", "账单金额", "账单人民币", "应还款额", "到期还款日", "最后还款日", "还款成功", "还款交易提醒", "账单已还清", "仍需还款",
        "存款", "朝朝宝", "转数快", "跨行转账", "自动转入", "非柜面支出限额",
        "刷卡金转入", "刷卡金返还", "刷卡金撤销", "返现撤销", "返现扣回", "返现退回", "刷卡金退回", "刷卡金扣回", "立返金撤销",
        "交易失败提醒", "交易未成功", "失败类型",
        "积分余额提醒", "消费达标", "消费满", "笔笔返", "已活动达标",
    ]

    private static let unsupportedCurrencyMarkers: [String] = [
        "EUR", "JPY", "GBP", "AUD", "CAD", "SGD", "TWD", "KRW", "CHF", "THB", "MYR",
        "欧元", "日元", "英镑", "澳元", "加元", "新币", "新加坡元", "台币", "新台币", "韩元", "泰铢",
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

    private static let bankContextKeywords: [String] = [
        "信用卡", "广发卡", "龙卡", "运通卡", "联名卡", "白金卡", "银行卡",
    ]

    private static let signatureBracketRegex = try! NSRegularExpression(
        pattern: #"【([^】]{2,20})】"#
    )

    private static let orderSuffixFalsePositiveRegex = try! NSRegularExpression(
        pattern: #"尾[号號]\s*[:：]?\s*\d{4}\s*的?订[单單]"#
    )

    private static let last4Regexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:尾[号號](?:[为為])?|卡末|結尾(?:號碼)?|结尾(?:号码)?|卡[号號][末后](?:4|四)位)\s*[:：]?\s*[（(]?\s*(\d{4})(?!\d)"#),
        try! NSRegularExpression(pattern: #"您\s*(\d{4})\s*的(?:信用|借记|储蓄)?卡"#),
        try! NSRegularExpression(pattern: #"(?:信用卡|广发卡|龙卡|银联卡)\s*[（(]?\s*(?:尾[号號]|-)?\s*(\d{4})\s*[）)]?(?!\d)"#),
        try! NSRegularExpression(pattern: #"(?:】|\s|^)(\d{4})\s*卡片"#),
    ]

    private static let structuredAmountLineRegex = try! NSRegularExpression(
        pattern: #"交易金额[：:]\s*([^\r\n。；]+)"#
    )

    private static let structuredRefundTypeRegex = try! NSRegularExpression(
        pattern: #"交易类型[：:]\s*[^\r\n]*(?:退款|退货|退税|撤销)"#
    )

    private static let inlineRefundRegex = try! NSRegularExpression(
        pattern: #"(?:消费退货(?:/退税)?|消费退款(?:/退税)?|消费撤销|交易撤销|退货|退款)\s*(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|¥|￥|\$)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    private static let inlineSpendRegex = try! NSRegularExpression(
        pattern: #"(?:支出\([^)\r\n]*消费[^)\r\n]*\)|卡付款交易\s*[:：]?|(?<=信用卡結尾\d{4})有|(?<=信用卡结尾\d{4})有|消费)\s*(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|¥|￥|\$)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    /// WeChat Pay official-account payment notice (`微信支付`):
    /// e.g. `已支付¥996.50 — 使用广发银行信用卡(2102)支付¥996.50 优惠...`
    private static let wechatPayCardSpendRegex = try! NSRegularExpression(
        pattern: #"使用([^\s()（）]{2,20}?)(?:信用卡|银行卡)\s*[（(]\s*(\d{4})\s*[）)]\s*支付\s*(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|¥|￥|\$)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    private static let structuredTimeLineRegex = try! NSRegularExpression(
        pattern: #"交易时间[：:]\s*([^\r\n]+)"#
    )

    private static let hsbcInlineSpendRegex = try! NSRegularExpression(
        pattern: #"(?:結尾(?:號碼)?|结尾(?:号码)?)\s*\d{4}[^\r\n]{0,20}(?:CNY|USD|HKD)\s*(\d[\d,]*(?:\.\d{1,2})?)"#
    )

    private static let amountTokenRegex = try! NSRegularExpression(
        pattern: #"(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|¥|￥|\$)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    private static let isoDateTimeRegex = try! NSRegularExpression(
        pattern: #"(\d{4})[-/](\d{1,2})[-/](\d{1,2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?"#
    )

    private static let fullDateTimeRegex = try! NSRegularExpression(
        pattern: #"(\d{2,4})年(\d{1,2})月(\d{1,2})[日号號]\s*(\d{1,2})[:：时点](\d{1,2})(?:[:：分](\d{1,2})秒?)?"#
    )

    private static let monthDayTimeRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})月(\d{1,2})[日号號]\s*(\d{1,2})[:：时点](\d{1,2})(?:[:：分](\d{1,2})秒?)?"#
    )

    private static let dayOnlyTimeRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{1,2})[日号號]\s*(\d{1,2})[:：时点](\d{1,2})(?:[:：分](\d{1,2})秒?)?"#
    )

    private static let monthDayOnlyRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})月(\d{1,2})[日号號]"#
    )

    private static let timeOnlyRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{1,2}):(\d{2})(?!\d)"#
    )

    private static let structuredMerchantRegex = try! NSRegularExpression(
        pattern: #"(?:交易说明|交易商户|交易地址)[：:]\s*([^\r\n]+)"#
    )

    private static let inlineMerchantRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"支出\(消费([^)\r\n]{2,30})\)"#),
        try! NSRegularExpression(pattern: #"在([^\s，。,]{2,26}?)(?:消费|退货|退款)"#),
        try! NSRegularExpression(pattern: #"交易\(([^)\r\n]{2,26})\)"#),
        try! NSRegularExpression(pattern: #"\d{1,2}:\d{2}([\u4e00-\u9fa5A-Za-z0-9\-]{2,18}?)消费"#),
    ]

    /// Deterministically parses a personal bank spend or refund notice (`messages` or `wx_official`).
    /// Returns `nil` for non-bank messages, articles, marketing, OTPs, statements, repayments, or unsupported currencies.
    public static func parse(_ source: SourceRecord) -> ParsedCardSpendNotice? {
        guard source.kind == .messages || source.kind == .wxOfficial else { return nil }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if excludedMarkers.contains(where: { text.contains($0) }) {
            return nil
        }

        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if orderSuffixFalsePositiveRegex.firstMatch(in: text, range: fullRange) != nil {
            return nil
        }

        let issuerKey = detectIssuerKey(text: text, senderId: source.senderId)
        let hasBankContext = issuerKey != nil || bankContextKeywords.contains(where: { text.contains($0) })
        guard hasBankContext else { return nil }

        guard let last4 = extractLast4(from: text) else { return nil }

        // Trim trailing balance / promotional footer so we never accidentally capture available credit limits.
        let actionSlice = sliceBeforeBalanceFooter(text)
        guard let (direction, amountMinorUnits, currency) = extractAmountAndDirection(
            fullText: text,
            actionSlice: actionSlice
        ) else {
            return nil
        }

        let timeSourceText: String = {
            if let m = structuredTimeLineRegex.firstMatch(in: text, range: fullRange),
               m.range(at: 1).location != NSNotFound {
                return ns.substring(with: m.range(at: 1))
            }
            return actionSlice
        }()
        let (occurredDay, occurredTimestamp, hasExactTimeOfDay) = extractOccurredTime(
            from: timeSourceText,
            receivedAt: source.receivedAt
        )
        let merchant = extractMerchant(from: text)

        return ParsedCardSpendNotice(
            last4: last4,
            issuerKey: issuerKey,
            direction: direction,
            amountMinorUnits: amountMinorUnits,
            currency: currency,
            merchantLabel: merchant,
            occurredDay: occurredDay,
            occurredTimestamp: occurredTimestamp,
            hasExactTimeOfDay: hasExactTimeOfDay
        )
    }

    /// Scans a batch of sources chronologically and records deterministic spend/refund `.delta` snapshots
    /// on matching active card-scoped tracked spend tasks (with automatic rolling-pool points sync `3A`).
    @discardableResult
    public static func syncParticipations(
        from sources: [SourceRecord],
        walletRepository: WalletRepository,
        filterOfferIds: Set<String>? = nil,
        referenceDate: CivilDate = ISO8601Timestamp.civilDate(from: Date()),
        now: String = ISO8601Timestamp.string()
    ) throws -> [WalletRepository.AutoSpendCommitItem] {
        let bankSources = sources.filter { $0.kind == .messages || $0.kind == .wxOfficial }
        guard !bankSources.isEmpty else { return [] }

        var parsedItems: [(source: SourceRecord, notice: ParsedCardSpendNotice)] = []
        for src in bankSources {
            if let notice = parse(src) {
                parsedItems.append((src, notice))
            }
        }
        guard !parsedItems.isEmpty else { return [] }
        parsedItems.sort {
            let l = FieldClock.key($0.notice.occurredTimestamp)
            let r = FieldClock.key($1.notice.occurredTimestamp)
            return l != r ? l < r : $0.source.id < $1.source.id
        }

        let targets = try walletRepository.fetchActiveCardScopedSpendTargets(asOf: referenceDate, now: now)
        guard !targets.participations.isEmpty else { return [] }

        var proposals: [WalletRepository.AutoSpendProposal] = []
        for (source, notice) in parsedItems {
            guard let holding = matchHolding(for: notice, in: targets.holdings) else { continue }
            for part in targets.participations where part.subjectHoldingId == holding.id {
                if let filterOfferIds, !filterOfferIds.contains(part.offerId) {
                    continue
                }
                guard let offer = targets.offersById[part.offerId],
                      let rules = offer.planningRules,
                      rules.isAutoSpendProgressEnabled,
                      let tiers = rules.tiers,
                      !tiers.isEmpty else {
                    continue
                }
                guard notice.occurredDay <= referenceDate, part.acceptsSpend(on: notice.occurredDay, offer: offer) else { continue }
                if notice.hasExactTimeOfDay, let cutoff = CalendarPlanner.offerValidityCutoff(for: offer),
                   let occurred = ISO8601Timestamp.date(from: notice.occurredTimestamp), occurred >= cutoff { continue }
                guard let deltaQuantity = matchedDeltaQuantity(for: notice, tiers: tiers) else {
                    continue
                }

                let originKey = "\(ProgressSnapshot.autoSpendOriginKeyPrefix)\(source.kind.rawValue):\(holding.id):\(part.periodKey):\(source.id)"
                let label = formatAutoSpendLabel(notice: notice, delta: deltaQuantity)
                let snippet = String(source.rawText.replacingOccurrences(of: "\n", with: " ").prefix(140))
                let sourceBlock = notice.hasExactTimeOfDay ? snippet : "[date-only] \(snippet)"
                let snapshot = ProgressSnapshot(
                    originKey: originKey,
                    label: label,
                    value: deltaQuantity,
                    progressKind: .delta,
                    cutoffDate: notice.occurredDay,
                    origin: .official,
                    sourceId: source.id,
                    sourceBlock: sourceBlock,
                    createdAt: notice.occurredTimestamp
                )
                proposals.append(
                    WalletRepository.AutoSpendProposal(
                        participationId: part.id,
                        snapshot: snapshot,
                        sourceKind: source.kind,
                        hasExactTimeOfDay: notice.hasExactTimeOfDay,
                        sourceStreamKey: source.streamKey
                    )
                )
            }
        }

        guard !proposals.isEmpty else { return [] }
        return try walletRepository.applyAutoSpendProgressProposals(
            proposals,
            asOf: referenceDate,
            now: now
        )
    }

    /// Rescans stored bank notices covering active card-scoped tracked periods (e.g. current month `4A`)
    /// and applies any missing deterministic spend/refund deltas idempotently.
    @discardableResult
    public static func rescanStoredBankNotices(
        sourceRepository: SourceRepository,
        walletRepository: WalletRepository,
        filterOfferIds: Set<String>? = nil,
        referenceDate: CivilDate = ISO8601Timestamp.civilDate(from: Date()),
        now: String = ISO8601Timestamp.string()
    ) throws -> [WalletRepository.AutoSpendCommitItem] {
        let targets = try walletRepository.fetchActiveCardScopedSpendTargets(asOf: referenceDate, now: now)
        let eligibleParts = targets.participations.filter { part in
            if let filterOfferIds, !filterOfferIds.contains(part.offerId) { return false }
            guard let offer = targets.offersById[part.offerId],
                  let rules = offer.planningRules,
                  rules.isAutoSpendProgressEnabled,
                  !(rules.tiers ?? []).isEmpty else {
                return false
            }
            guard let bounds = CalendarPlanner.periodBounds(for: part.periodKey) else { return false }
            return bounds.start <= referenceDate && bounds.end >= referenceDate
        }
        guard !eligibleParts.isEmpty else { return [] }

        let earliestStart = eligibleParts
            .compactMap { CalendarPlanner.periodBounds(for: $0.periodKey)?.start }
            .min() ?? CivilDate(year: referenceDate.year, month: referenceDate.month, day: 1)
        // Subtract 1 day for UTC timezone safety around midnight.
        let queryStart = earliestStart.addingDays(-1)
        let startISO = "\(queryStart.isoString)T00:00:00.000Z"
        let stored = try sourceRepository.fetchBankNoticeSources(since: startISO)
        guard !stored.isEmpty else { return [] }
        return try syncParticipations(
            from: stored,
            walletRepository: walletRepository,
            filterOfferIds: filterOfferIds,
            referenceDate: referenceDate,
            now: now
        )
    }

    // MARK: - Private Matching & Parsing Helpers

    private static func matchHolding(
        for notice: ParsedCardSpendNotice,
        in holdings: [HoldingRecord]
    ) -> HoldingRecord? {
        let candidates = holdings.filter { h in
            guard h.active, h.kind == .card, h.last4 == notice.last4 else { return false }
            if let key = notice.issuerKey {
                return IssuerRegistry.canonicalKey(for: h.institution) == key
            }
            return true
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func matchedDeltaQuantity(
        for notice: ParsedCardSpendNotice,
        tiers: [SpendTier]
    ) -> ScaledQuantity? {
        if tiers.contains(where: { $0.threshold.unit == notice.currency }) {
            return ScaledQuantity(minorUnits: notice.signedAmountMinorUnits, unit: notice.currency)
        }
        if tiers.contains(where: { $0.threshold.unit == .count }) {
            let signedCount: Int64 = notice.direction == .refund ? -100 : 100
            return ScaledQuantity(minorUnits: signedCount, unit: .count)
        }
        return nil
    }

    private static func formatAutoSpendLabel(
        notice: ParsedCardSpendNotice,
        delta: ScaledQuantity
    ) -> String {
        let prefix = delta.minorUnits >= 0 ? "+" : ""
        let amountText: String = {
            if delta.unit == .count {
                return delta.minorUnits >= 0 ? "+1 笔" : "-1 笔"
            }
            return "\(prefix)\(delta.formattedString)"
        }()
        if let merchant = notice.merchantLabel, !merchant.isEmpty {
            return notice.direction == .refund
                ? "退款·\(merchant) \(amountText)"
                : "\(merchant) \(amountText)"
        }
        return notice.direction == .refund
            ? "消费退款 \(amountText)"
            : "刷卡消费 \(amountText)"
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
            let digits = sender.filter(\.isNumber)
            for item in shortcodeIssuerMap where digits.hasSuffix(item.suffix) {
                return item.key
            }
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: sender), known.domain == .bank {
                return known.key
            }
        }
        if let wxPayMatch = wechatPayCardSpendRegex.firstMatch(in: text, range: full),
           wxPayMatch.range(at: 1).location != NSNotFound {
            let bankRaw = ns.substring(with: wxPayMatch.range(at: 1))
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: bankRaw), known.domain == .bank {
                return known.key
            }
        }
        let prefix = String(text.prefix(60))
        if prefix.contains("招商永隆") || prefix.contains("永隆銀行") || prefix.contains("永隆银行") {
            return "cmbwlb"
        }
        if prefix.contains("滙豐") || prefix.contains("匯豐") || prefix.contains("汇丰") || prefix.uppercased().contains("HSBC") {
            return "hsbc"
        }
        return nil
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

    private static func sliceBeforeBalanceFooter(_ text: String) -> String {
        let cutMarkers = ["可用额度", "可用余额", "当前可用", "现人民币可用", "点击", "详询", "如懷疑", "如怀疑", "https://", "http://"]
        var endIndex = text.endIndex
        for marker in cutMarkers {
            if let range = text.range(of: marker), range.lowerBound < endIndex {
                endIndex = range.lowerBound
            }
        }
        return String(text[..<endIndex])
    }

    private static func extractAmountAndDirection(
        fullText: String,
        actionSlice: String
    ) -> (ParsedCardSpendNotice.Direction, Int64, MeasureUnit)? {
        let nsFull = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsFull.length)

        // 1. Structured official-account notice (`交易金额：...`)
        if let amtLineMatch = structuredAmountLineRegex.firstMatch(in: fullText, range: fullRange),
           amtLineMatch.range(at: 1).location != NSNotFound {
            let amtLine = nsFull.substring(with: amtLineMatch.range(at: 1))
            let isRefund = structuredRefundTypeRegex.firstMatch(in: fullText, range: fullRange) != nil
                || fullText.contains("消费退款") || fullText.contains("消费退货") || fullText.contains("消费撤销")
            let isSpend = !isRefund && (
                fullText.contains("消费")
                    || fullText.contains("预授权完成")
                    || fullText.contains("网上交易")
                    || fullText.contains("交易成功提醒")
                    || fullText.contains("成功交易")
            )
            guard isRefund || isSpend else { return nil }
            guard let (minorUnits, currency) = parseAmountAndCurrency(from: amtLine) else { return nil }
            return (isRefund ? .refund : .spend, minorUnits, currency)
        }

        // 1b. WeChat Pay official-account payment notice (`使用XXX银行信用卡(XXXX)支付¥...`).
        if !fullText.contains("退款"),
           !fullText.contains("退货"),
           !fullText.contains("退回"),
           !fullText.contains("撤销"),
           let wxMatch = wechatPayCardSpendRegex.firstMatch(in: fullText, range: fullRange) {
            let matchedSlice = nsFull.substring(with: wxMatch.range)
            let preCurrency = wxMatch.range(at: 3).location != NSNotFound ? nsFull.substring(with: wxMatch.range(at: 3)) : nil
            let rawNumber = wxMatch.range(at: 4).location != NSNotFound
                ? nsFull.substring(with: wxMatch.range(at: 4)).replacingOccurrences(of: ",", with: "")
                : ""
            let postCurrency = wxMatch.range(at: 5).location != NSNotFound ? nsFull.substring(with: wxMatch.range(at: 5)) : nil
            if let decimal = Decimal(string: rawNumber), decimal > 0 {
                let upperSlice = matchedSlice.uppercased()
                if !unsupportedCurrencyMarkers.contains(where: { upperSlice.contains($0) || matchedSlice.contains($0) }),
                   let unit = resolveCurrency(pre: preCurrency, post: postCurrency) {
                    let qty = ScaledQuantity(decimal: decimal, unit: unit)
                    if qty.minorUnits > 0, qty.minorUnits <= 10_000_000_000 {
                        return (.spend, qty.minorUnits, unit)
                    }
                }
            }
        }

        let nsAction = actionSlice as NSString
        let actionRange = NSRange(location: 0, length: nsAction.length)

        // 2. Inline bank SMS refund / reversal (checked before spend because "消费退货" contains "消费").
        if let match = inlineRefundRegex.firstMatch(in: actionSlice, range: actionRange) {
            guard let (minorUnits, currency) = parseCapturedAmount(match: match, in: nsAction, context: actionSlice) else {
                return nil
            }
            return (.refund, minorUnits, currency)
        }

        // 3. Inline bank SMS spend.
        if let match = inlineSpendRegex.firstMatch(in: actionSlice, range: actionRange) {
            guard let (minorUnits, currency) = parseCapturedAmount(match: match, in: nsAction, context: actionSlice) else {
                return nil
            }
            return (.spend, minorUnits, currency)
        }

        // 4. HSBC compact SMS format: `信用卡結尾7583有CNY1,541.00交易(CTRIP)`
        if let match = hsbcInlineSpendRegex.firstMatch(in: actionSlice, range: actionRange) {
            let matchedText = nsAction.substring(with: match.range)
            guard let (minorUnits, currency) = parseAmountAndCurrency(from: matchedText) else { return nil }
            return (.spend, minorUnits, currency)
        }

        return nil
    }

    private static func parseAmountAndCurrency(from fragment: String) -> (Int64, MeasureUnit)? {
        let upper = fragment.uppercased()
        if unsupportedCurrencyMarkers.contains(where: { upper.contains($0) || fragment.contains($0) }) {
            return nil
        }
        let ns = fragment as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = amountTokenRegex.firstMatch(in: fragment, range: range) else { return nil }
        return parseCapturedAmount(match: match, in: ns, context: fragment)
    }

    private static func parseCapturedAmount(
        match: NSTextCheckingResult,
        in ns: NSString,
        context: String
    ) -> (Int64, MeasureUnit)? {
        let upperContext = context.uppercased()
        if unsupportedCurrencyMarkers.contains(where: { upperContext.contains($0) || context.contains($0) }) {
            return nil
        }
        let preCurrency = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : nil
        guard match.range(at: 2).location != NSNotFound else { return nil }
        let rawNumber = ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")
        let postCurrency = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil

        guard let decimal = Decimal(string: rawNumber), decimal > 0 else { return nil }
        let qty = ScaledQuantity(decimal: decimal, unit: .cny)
        guard qty.minorUnits > 0, qty.minorUnits <= 10_000_000_000 else { return nil }

        let unit = resolveCurrency(pre: preCurrency, post: postCurrency)
        guard let unit else { return nil }
        return (qty.minorUnits, unit)
    }

    private static func resolveCurrency(pre: String?, post: String?) -> MeasureUnit? {
        for token in [pre, post].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }) where !token.isEmpty {
            let up = token.uppercased()
            if up == "USD" || token == "美元" || token == "$" { return .usd }
            if up == "HKD" || token == "港币" || token == "港幣" { return .hkd }
            if up == "CNY" || up == "RMB" || token == "人民币" || token == "人民幣" || token == "¥" || token == "￥" || token == "元" {
                return .cny
            }
        }
        return nil
    }

    private static func extractOccurredTime(
        from text: String,
        receivedAt: String
    ) -> (CivilDate, String, Bool) {
        let fallbackDay = ISO8601Timestamp.civilDate(from: receivedAt)
            ?? ISO8601Timestamp.civilDate(from: Date())
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let m = isoDateTimeRegex.firstMatch(in: text, range: full),
           let year = Int(ns.substring(with: m.range(at: 1))), (2000...2100).contains(year),
           let month = Int(ns.substring(with: m.range(at: 2))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 3))), (1...31).contains(day),
           let hour = Int(ns.substring(with: m.range(at: 4))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 5))), (0...59).contains(minute) {
            let sec = (m.range(at: 6).location != NSNotFound ? Int(ns.substring(with: m.range(at: 6))) : nil) ?? 0
            let civil = CivilDate(year: year, month: month, day: day)
            let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
            return (civil, iso, true)
        }

        if let m = fullDateTimeRegex.firstMatch(in: text, range: full),
           let rawYear = Int(ns.substring(with: m.range(at: 1))),
           let month = Int(ns.substring(with: m.range(at: 2))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 3))), (1...31).contains(day),
           let hour = Int(ns.substring(with: m.range(at: 4))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 5))), (0...59).contains(minute) {
            let year = rawYear < 100 ? (2000 + rawYear) : rawYear
            let sec = (m.range(at: 6).location != NSNotFound ? Int(ns.substring(with: m.range(at: 6))) : nil) ?? 0
            let civil = CivilDate(year: year, month: month, day: day)
            let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
            return (civil, iso, true)
        }

        if let m = monthDayTimeRegex.firstMatch(in: text, range: full),
           let month = Int(ns.substring(with: m.range(at: 1))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 2))), (1...31).contains(day),
           let hour = Int(ns.substring(with: m.range(at: 3))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 4))), (0...59).contains(minute) {
            let year = inferYear(month: month, near: fallbackDay)
            let sec = (m.range(at: 5).location != NSNotFound ? Int(ns.substring(with: m.range(at: 5))) : nil) ?? 0
            let civil = CivilDate(year: year, month: month, day: day)
            let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
            return (civil, iso, true)
        }

        if let m = dayOnlyTimeRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(day),
           let hour = Int(ns.substring(with: m.range(at: 2))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 3))), (0...59).contains(minute) {
            var year = fallbackDay.year
            var month = fallbackDay.month
            // Handle 1st-of-month delayed SMS referencing last day of previous month.
            if day > fallbackDay.day + 15 {
                month -= 1
                if month == 0 {
                    month = 12
                    year -= 1
                }
            }
            let sec = (m.range(at: 4).location != NSNotFound ? Int(ns.substring(with: m.range(at: 4))) : nil) ?? 0
            let civil = CivilDate(year: year, month: month, day: day)
            let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
            return (civil, iso, true)
        }

        if let m = monthDayOnlyRegex.firstMatch(in: text, range: full),
           let month = Int(ns.substring(with: m.range(at: 1))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 2))), (1...31).contains(day) {
            let year = inferYear(month: month, near: fallbackDay)
            let civil = CivilDate(year: year, month: month, day: day)
            let iso: String
            if civil == fallbackDay {
                iso = receivedAt
            } else {
                iso = makeShanghaiTimestamp(day: civil, hour: 12, minute: 0, second: 0) ?? receivedAt
            }
            return (civil, iso, false)
        }

        if let m = timeOnlyRegex.firstMatch(in: text, range: full),
           let hour = Int(ns.substring(with: m.range(at: 1))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 2))), (0...59).contains(minute) {
            let iso = makeShanghaiTimestamp(day: fallbackDay, hour: hour, minute: minute, second: 0) ?? receivedAt
            return (fallbackDay, iso, true)
        }

        return (fallbackDay, receivedAt, true)
    }

    private static func inferYear(month: Int, near ref: CivilDate) -> Int {
        if month > ref.month && (month - ref.month) >= 6 {
            return ref.year - 1
        }
        if month < ref.month && (ref.month - month) >= 6 {
            return ref.year + 1
        }
        return ref.year
    }

    private static func makeShanghaiTimestamp(day: CivilDate, hour: Int, minute: Int, second: Int) -> String? {
        var comps = DateComponents()
        comps.calendar = ISO8601Timestamp.gregorianCalendar(for: ISO8601Timestamp.shanghaiTimeZone)
        comps.timeZone = ISO8601Timestamp.shanghaiTimeZone
        comps.year = day.year
        comps.month = day.month
        comps.day = day.day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let date = comps.date else { return nil }
        return ISO8601Timestamp.string(from: date)
    }

    private static func extractMerchant(from text: String) -> String? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let m = structuredMerchantRegex.firstMatch(in: text, range: full),
           m.range(at: 1).location != NSNotFound {
            return sanitizeMerchant(ns.substring(with: m.range(at: 1)))
        }
        for regex in inlineMerchantRegexes {
            if let m = regex.firstMatch(in: text, range: full),
               m.range(at: 1).location != NSNotFound {
                if let cleaned = sanitizeMerchant(ns.substring(with: m.range(at: 1))) {
                    return cleaned
                }
            }
        }
        return nil
    }

    private static func sanitizeMerchant(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for cut in ["http", "可用额度", "可用余额", "点击查看", "首签还款宝"] {
            if let range = trimmed.range(of: cut) {
                trimmed = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        while trimmed.hasSuffix("…") || trimmed.hasSuffix("...") || trimmed.hasSuffix("。") {
            trimmed.removeLast()
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        if trimmed.count > 24 {
            return String(trimmed.prefix(24))
        }
        return trimmed
    }
}
