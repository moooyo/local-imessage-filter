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
    public let receivedAt: String?
    let channel: SpendChannelEvidence

    public init(
        last4: String,
        issuerKey: String?,
        direction: Direction,
        amountMinorUnits: Int64,
        currency: MeasureUnit,
        merchantLabel: String?,
        occurredDay: CivilDate,
        occurredTimestamp: String,
        hasExactTimeOfDay: Bool,
        transaction: String = "",
        receivedAt: String? = nil,
        isWeChatPayNotice: Bool = false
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
        self.receivedAt = receivedAt
        channel = SpendChannelEvidence(
            transaction: transaction,
            merchant: merchantLabel,
            explicitMethod: isWeChatPayNotice ? .weChat : nil
        )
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
    /// Always disqualify the entire notice regardless of footer position.
    private static let fullTextExcludedMarkers: [String] = [
        "mp.weixin.qq.com",
        "验证码", "驗證碼", "动态码", "校验码", "动态密码", "确认码", "授权码",
        "交易失败提醒", "交易未成功", "失败类型",
        "积分余额提醒",
    ]

    /// Checked on the pre-footer action slice (and structured `交易类型` line) so promotional footers after
    /// `可用额度`/`点击` never drop real spend notices.
    private static let actionExcludedMarkers: [String] = [
        "拒收请回复", "退订请回复", "拒收回复", "诚邀您参与", "点击报名", "先到先得", "限时优惠", "名额有限",
        "账单分期", "现金分期", "消费分期", "分期利息", "分期还款", "可申请办理", "最低还款", "临时额度", "临额调整", "可临时提额", "预授信",
        "本期账单", "账单金额", "账单人民币", "应还款额", "到期还款日", "最后还款日", "还款成功", "还款交易提醒", "账单已还清", "仍需还款",
        "存款", "朝朝宝", "转数快", "跨行转账", "自动转入", "非柜面支出限额",
        "刷卡金转入", "刷卡金返还", "刷卡金撤销", "返现撤销", "返现扣回", "返现退回", "刷卡金退回", "刷卡金扣回", "立返金撤销",
        "消费达标", "消费满", "笔笔返", "已活动达标",
    ]

    private static let nonSpendTypeMarkers: [String] = [
        "取现", "取現", "提现", "提現", "年费", "年費", "自动还款", "自動還款", "溢缴款", "溢繳款",
    ]

    private static let unsupportedChineseCurrencyMarkers: [String] = [
        "欧元", "歐元", "日元", "日圓", "英镑", "英鎊", "澳元", "加元",
        "新币", "新加坡元", "台币", "新台币", "新台幣", "韩元", "韓元", "泰铢", "泰銖",
        "瑞郎", "瑞士法郎", "纽元", "新西兰元", "马币", "€", "£",
    ]

    /// Unsupported prefixed/postfixed dollar currencies rejected before bare `$` can match `.usd`.
    private static let unsupportedDollarRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:(?<![A-Za-z])(?:SG|NT|TW|AU|CA|NZ|MX|S|A|C)\$\s*[-+]?\d|\d\s*(?:SG|NT|TW|AU|CA|NZ|MX|S|A|C)\$(?![A-Za-z]))"#
    )

    /// Word-boundary ISO currency codes adjacent to an amount or currency delimiter (never matching merchant names like AUDI / AUDIO / ACADEMY / ARCADE / EUROPE).
    private static let unsupportedISOAdjacentRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:(?<![A-Za-z])(?:EUR|JPY|GBP|AUD|CAD|SGD|TWD|KRW|CHF|THB|MYR|NZD|MXN)(?![A-Za-z])\s*[-+]?\d|\d\s*[（(]?\s*(?<![A-Za-z])(?:EUR|JPY|GBP|AUD|CAD|SGD|TWD|KRW|CHF|THB|MYR|NZD|MXN)(?![A-Za-z]))"#
    )

    /// Standalone word-boundary ISO currency code check used only on amount-only fragments (e.g. `交易金额：...`).
    private static let unsupportedISOStandaloneRegex = try! NSRegularExpression(
        pattern: #"(?i)(?<![A-Za-z])(?:EUR|JPY|GBP|AUD|CAD|SGD|TWD|KRW|CHF|THB|MYR|NZD|MXN)(?![A-Za-z])"#
    )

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
        try! NSRegularExpression(pattern: #"(?:信用卡|广发卡|龙卡|银联卡)\s*[（(]?\s*(?:尾[号號]|-)?\s*(\d{4})(?!\d|年)\s*[）)]?(?!\d|年)"#),
        try! NSRegularExpression(pattern: #"(?:】|\s|^)(\d{4})\s*卡片"#),
    ]

    private static let structuredTypeLineRegex = try! NSRegularExpression(
        pattern: #"交易类型[：:]\s*([^\r\n]+)"#
    )

    private static let structuredAmountLineRegex = try! NSRegularExpression(
        pattern: #"交易金额[：:]\s*([^\r\n。；]+)"#
    )

    private static let structuredRefundTypeRegex = try! NSRegularExpression(
        pattern: #"交易类型[：:]\s*[^\r\n]*(?:退款|退货|退税|撤[销消]|冲正|退回)"#
    )

    private static let inlineRefundRegex = try! NSRegularExpression(
        pattern: #"(?:消费退货(?:/退税)?|消费退款(?:/退税)?|消费撤[销消]|交易撤[销消]|消费冲正|交易冲正|消费退回|退货|退款|冲正|退回|撤[销消])\s*(?:(-)\s*)?(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|HK\$|US\$|RMB|¥|￥|(?<![A-Za-z])\$)\s*)?(?:(-)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    private static let inlineSpendRegex = try! NSRegularExpression(
        pattern: #"(?:支出\([^)\r\n]*消费[^)\r\n]*\)|卡付款交易\s*[:：]?|(?<=信用卡結尾\d{4})有|(?<=信用卡结尾\d{4})有|消费)\s*(?:(-)\s*)?(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|HK\$|US\$|RMB|¥|￥|(?<![A-Za-z])\$)\s*)?(?:(-)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    /// WeChat Pay official-account payment notice (`微信支付`):
    /// e.g. `已支付¥996.50 — 使用广发银行信用卡(2102)支付¥996.50 优惠...`
    private static let wechatPayCardSpendRegex = try! NSRegularExpression(
        pattern: #"使用([^\s()（）]{2,20}?)(?:信用卡|银行卡)\s*[（(]\s*(\d{4})\s*[）)]\s*支付\s*(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|HK\$|US\$|RMB|¥|￥|(?<![A-Za-z])\$)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
    )

    private static let structuredTimeLineRegex = try! NSRegularExpression(
        pattern: #"交易时间[：:]\s*([^\r\n]+)"#
    )

    /// Captures ONLY the currency+amount after `結尾/结尾 \d{4}` so card `last4` is never parsed as the spend amount.
    private static let hsbcInlineSpendRegex = try! NSRegularExpression(
        pattern: #"(?:結尾(?:號碼)?|结尾(?:号码)?)\s*\d{4}[^\r\n]{0,20}((?:-\s*)?(?:CNY|USD|HKD|HK\$|US\$|RMB|人民币|人民幣|美元|港币|港幣|¥|￥|(?<![A-Za-z])\$)\s*(?:-\s*)?\d[\d,]*(?:\.\d{1,2})?)"#
    )

    private static let amountTokenRegex = try! NSRegularExpression(
        pattern: #"(?:(-)\s*)?(?:(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|HK\$|US\$|RMB|¥|￥|(?<![A-Za-z])\$)\s*)?(?:(-)\s*)?(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[（(]?\s*(人民币|人民幣|美元|港币|港幣|CNY|USD|HKD|RMB|元)\s*[）)]?)?"#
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
    /// Returns `nil` for non-bank messages, debit-card alerts, articles, marketing, OTPs, statements, repayments,
    /// non-spend transaction types, or unsupported currencies.
    public static func parse(_ source: SourceRecord) -> ParsedCardSpendNotice? {
        guard source.kind == .messages || source.kind == .wxOfficial else { return nil }
        let text = source.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if fullTextExcludedMarkers.contains(where: { text.contains($0) }) {
            return nil
        }

        // Reject explicit debit-card notices when no credit-card context is present.
        if (text.contains("借记卡") || text.contains("储蓄卡") || text.contains("借記卡") || text.contains("儲蓄卡"))
            && !text.contains("信用卡") {
            return nil
        }

        // Trim trailing balance / promotional footer BEFORE checking promotional excluded markers so real
        // large-spend notices carrying installment or campaign footers after `可用额度`/`点击` are preserved.
        let actionSlice = sliceBeforeBalanceFooter(text)
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let structuredTypeLine: String? = {
            if let m = structuredTypeLineRegex.firstMatch(in: text, range: fullRange),
               m.range(at: 1).location != NSNotFound {
                return ns.substring(with: m.range(at: 1))
            }
            return nil
        }()
        if actionExcludedMarkers.contains(where: { actionSlice.contains($0) })
            || (structuredTypeLine.map({ line in actionExcludedMarkers.contains(where: { line.contains($0) }) }) ?? false) {
            return nil
        }
        if hasExcludedNonSpendType(in: actionSlice)
            || (structuredTypeLine.map(hasExcludedNonSpendType(in:)) ?? false) {
            return nil
        }

        if orderSuffixFalsePositiveRegex.firstMatch(in: text, range: fullRange) != nil {
            return nil
        }

        let issuerKey = detectIssuerKey(text: text, senderId: source.senderId)
        let hasBankContext = issuerKey != nil || bankContextKeywords.contains(where: { text.contains($0) })
        guard hasBankContext else { return nil }

        guard let last4 = extractLast4(from: text) else { return nil }

        guard let (direction, amountMinorUnits, currency) = extractAmountAndDirection(
            fullText: text,
            actionSlice: actionSlice,
            structuredTypeLine: structuredTypeLine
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
        let isWeChatPayNotice = source.kind == .wxOfficial && (
            IssuerRegistry.canonicalKey(for: source.senderId ?? "") == "wechatpay"
                || source.streamKey == "wxdb:gh_3dfda90e39d6"
                || wechatPayCardSpendRegex.firstMatch(in: text, range: fullRange) != nil
        )

        return ParsedCardSpendNotice(
            last4: last4,
            issuerKey: issuerKey,
            direction: direction,
            amountMinorUnits: amountMinorUnits,
            currency: currency,
            merchantLabel: merchant,
            occurredDay: occurredDay,
            occurredTimestamp: occurredTimestamp,
            hasExactTimeOfDay: hasExactTimeOfDay,
            transaction: actionSlice,
            receivedAt: source.receivedAt,
            isWeChatPayNotice: isWeChatPayNotice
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
                guard part.acceptsAutoSpend(notice, offer: offer, card: holding, asOf: referenceDate),
                      let deltaQuantity = matchedDeltaQuantity(for: notice, tiers: tiers) else {
                    continue
                }

                let originKey = "\(ProgressSnapshot.autoSpendOriginKeyPrefix)\(source.kind.rawValue):\(holding.id):\(part.periodKey):\(source.id)"
                let label = formatAutoSpendLabel(merchant: notice.merchantLabel, delta: deltaQuantity)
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
                        notice: notice,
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

    static func matchHolding(
        for notice: ParsedCardSpendNotice,
        in holdings: [HoldingRecord]
    ) -> HoldingRecord? {
        let candidates = holdings.filter { h in
            guard h.active, h.kind == .card,
                  h.cardType == .credit || h.cardType == nil,
                  h.last4 == notice.last4 else { return false }
            if let key = notice.issuerKey {
                return IssuerRegistry.canonicalKey(for: h.institution) == key
            }
            return true
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    static func matchedDeltaQuantity(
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

    static func formatAutoSpendLabel(
        merchant: String?,
        delta: ScaledQuantity
    ) -> String {
        let prefix = delta.minorUnits >= 0 ? "+" : ""
        let amountText: String = {
            if delta.unit == .count {
                return delta.minorUnits >= 0 ? "+1 笔" : "-1 笔"
            }
            return "\(prefix)\(delta.formattedString)"
        }()
        if let merchant, !merchant.isEmpty {
            return delta.minorUnits < 0
                ? "退款·\(merchant) \(amountText)"
                : "\(merchant) \(amountText)"
        }
        return delta.minorUnits < 0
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
            if let matched = IssuerRegistry.matchSenderShortcode(sender), matched.domain == .bank {
                return matched.key
            }
            let digits = sender.filter(\.isNumber)
            if digits.hasPrefix("86"),
               let matched = IssuerRegistry.matchSenderShortcode(String(digits.dropFirst(2))),
               matched.domain == .bank {
                return matched.key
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

    private static func hasExcludedNonSpendType(in text: String) -> Bool {
        if nonSpendTypeMarkers.contains(where: { text.contains($0) }) {
            return true
        }
        if (text.contains("预授权") || text.contains("預授權"))
            && !text.contains("预授权完成") && !text.contains("預授權完成") {
            return true
        }
        return false
    }

    private static func containsUnsupportedCurrency(in text: String, isAmountOnlyFragment: Bool = false) -> Bool {
        if unsupportedChineseCurrencyMarkers.contains(where: { text.contains($0) }) {
            return true
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if unsupportedDollarRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if unsupportedISOAdjacentRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if isAmountOnlyFragment && unsupportedISOStandaloneRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        return false
    }

    private static func hasRefundKeyword(in text: String) -> Bool {
        ["冲正", "退回", "退款", "退货", "撤销", "撤消"].contains(where: { text.contains($0) })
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
        actionSlice: String,
        structuredTypeLine: String?
    ) -> (ParsedCardSpendNotice.Direction, Int64, MeasureUnit)? {
        let nsFull = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsFull.length)

        // 1. Structured official-account notice (`交易金额：...`)
        if let amtLineMatch = structuredAmountLineRegex.firstMatch(in: fullText, range: fullRange),
           amtLineMatch.range(at: 1).location != NSNotFound {
            let amtLine = nsFull.substring(with: amtLineMatch.range(at: 1))
            let typeText = structuredTypeLine ?? actionSlice
            let isRefund = structuredRefundTypeRegex.firstMatch(in: fullText, range: fullRange) != nil
                || hasRefundKeyword(in: typeText)
                || fullText.contains("消费退款") || fullText.contains("消费退货")
                || fullText.contains("消费撤销") || fullText.contains("消费撤消")
                || fullText.contains("消费冲正") || fullText.contains("交易冲正")
            let isSpend = !isRefund && (
                fullText.contains("消费")
                    || fullText.contains("预授权完成")
                    || fullText.contains("网上交易")
                    || fullText.contains("交易成功提醒")
                    || fullText.contains("成功交易")
            )
            guard isRefund || isSpend else { return nil }
            guard let (minorUnits, currency, isNegative) = parseAmountAndCurrency(
                from: amtLine,
                isAmountOnlyFragment: true
            ) else { return nil }
            let direction: ParsedCardSpendNotice.Direction = (isRefund || isNegative) ? .refund : .spend
            return (direction, minorUnits, currency)
        }

        // 1b. WeChat Pay official-account payment notice (`使用XXX银行信用卡(XXXX)支付¥...`).
        if !hasRefundKeyword(in: actionSlice),
           let wxMatch = wechatPayCardSpendRegex.firstMatch(in: fullText, range: fullRange) {
            let matchedSlice = nsFull.substring(with: wxMatch.range)
            if !containsUnsupportedCurrency(in: matchedSlice) {
                let preCurrency = wxMatch.range(at: 3).location != NSNotFound ? nsFull.substring(with: wxMatch.range(at: 3)) : nil
                let rawNumber = wxMatch.range(at: 4).location != NSNotFound
                    ? nsFull.substring(with: wxMatch.range(at: 4)).replacingOccurrences(of: ",", with: "")
                    : ""
                let postCurrency = wxMatch.range(at: 5).location != NSNotFound ? nsFull.substring(with: wxMatch.range(at: 5)) : nil
                if let decimal = Decimal(string: rawNumber), decimal > 0,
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

        // 2. Inline bank SMS refund / reversal (checked before spend because "消费退货"/"消费冲正" contain "消费").
        if let match = inlineRefundRegex.firstMatch(in: actionSlice, range: actionRange) {
            guard let (minorUnits, currency, _) = parseCapturedAmount(match: match, in: nsAction, context: actionSlice) else {
                return nil
            }
            return (.refund, minorUnits, currency)
        }

        // 3. Inline bank SMS spend (negative sign or reversal wording in actionSlice still resolves to `.refund`).
        if let match = inlineSpendRegex.firstMatch(in: actionSlice, range: actionRange) {
            guard let (minorUnits, currency, isNegative) = parseCapturedAmount(match: match, in: nsAction, context: actionSlice) else {
                return nil
            }
            let direction: ParsedCardSpendNotice.Direction = (isNegative || hasRefundKeyword(in: actionSlice)) ? .refund : .spend
            return (direction, minorUnits, currency)
        }

        // 4. HSBC compact SMS format: extract ONLY the currency+amount captured after `結尾/结尾 \d{4}`.
        if let match = hsbcInlineSpendRegex.firstMatch(in: actionSlice, range: actionRange),
           match.range(at: 1).location != NSNotFound {
            guard !containsUnsupportedCurrency(in: actionSlice) else { return nil }
            let amountFragment = nsAction.substring(with: match.range(at: 1))
            guard let (minorUnits, currency, isNegative) = parseAmountAndCurrency(
                from: amountFragment,
                isAmountOnlyFragment: true
            ) else { return nil }
            let direction: ParsedCardSpendNotice.Direction = (isNegative || hasRefundKeyword(in: actionSlice)) ? .refund : .spend
            return (direction, minorUnits, currency)
        }

        return nil
    }

    private static func parseAmountAndCurrency(
        from fragment: String,
        isAmountOnlyFragment: Bool = false
    ) -> (Int64, MeasureUnit, Bool)? {
        if containsUnsupportedCurrency(in: fragment, isAmountOnlyFragment: isAmountOnlyFragment) {
            return nil
        }
        let ns = fragment as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = amountTokenRegex.firstMatch(in: fragment, range: range) else { return nil }
        return parseCapturedAmount(
            match: match,
            in: ns,
            context: fragment,
            isAmountOnlyFragment: isAmountOnlyFragment
        )
    }

    private static func parseCapturedAmount(
        match: NSTextCheckingResult,
        in ns: NSString,
        context: String,
        isAmountOnlyFragment: Bool = false
    ) -> (Int64, MeasureUnit, Bool)? {
        if containsUnsupportedCurrency(in: context, isAmountOnlyFragment: isAmountOnlyFragment) {
            return nil
        }
        let hasLeadingMinus = match.range(at: 1).location != NSNotFound
        let preCurrency = match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : nil
        let hasInnerMinus = match.range(at: 3).location != NSNotFound
        guard match.range(at: 4).location != NSNotFound else { return nil }
        let rawNumber = ns.substring(with: match.range(at: 4)).replacingOccurrences(of: ",", with: "")
        let postCurrency = match.range(at: 5).location != NSNotFound ? ns.substring(with: match.range(at: 5)) : nil

        guard let decimal = Decimal(string: rawNumber), decimal > 0 else { return nil }
        let qty = ScaledQuantity(decimal: decimal, unit: .cny)
        guard qty.minorUnits > 0, qty.minorUnits <= 10_000_000_000 else { return nil }

        let unit = resolveCurrency(pre: preCurrency, post: postCurrency)
        guard let unit else { return nil }
        return (qty.minorUnits, unit, hasLeadingMinus || hasInnerMinus)
    }

    private static func resolveCurrency(pre: String?, post: String?) -> MeasureUnit? {
        for token in [pre, post].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }) where !token.isEmpty {
            let up = token.uppercased()
            if up == "HKD" || up == "HK$" || token == "港币" || token == "港幣" { return .hkd }
            if up == "USD" || up == "US$" || token == "美元" || token == "$" { return .usd }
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
           let day = Int(ns.substring(with: m.range(at: 3))), (1...CivilDate.daysInMonth(year: year, month: month)).contains(day),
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
           let day = Int(ns.substring(with: m.range(at: 3))),
           let hour = Int(ns.substring(with: m.range(at: 4))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 5))), (0...59).contains(minute) {
            let year = rawYear < 100 ? (2000 + rawYear) : rawYear
            if (1...CivilDate.daysInMonth(year: year, month: month)).contains(day) {
                let sec = (m.range(at: 6).location != NSNotFound ? Int(ns.substring(with: m.range(at: 6))) : nil) ?? 0
                let civil = CivilDate(year: year, month: month, day: day)
                let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
                return (civil, iso, true)
            }
        }

        if let m = monthDayTimeRegex.firstMatch(in: text, range: full),
           let month = Int(ns.substring(with: m.range(at: 1))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 2))),
           let hour = Int(ns.substring(with: m.range(at: 3))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 4))), (0...59).contains(minute) {
            let year = inferYear(month: month, near: fallbackDay)
            if (1...CivilDate.daysInMonth(year: year, month: month)).contains(day) {
                let sec = (m.range(at: 5).location != NSNotFound ? Int(ns.substring(with: m.range(at: 5))) : nil) ?? 0
                let civil = CivilDate(year: year, month: month, day: day)
                let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
                return (civil, iso, true)
            }
        }

        if let m = dayOnlyTimeRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(day),
           let hour = Int(ns.substring(with: m.range(at: 2))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 3))), (0...59).contains(minute) {
            var year = fallbackDay.year
            var month = fallbackDay.month
            // Handle 1st-of-month delayed SMS referencing last day of previous month,
            // and reverse month-boundary clock skew (e.g., Dec 31 receiving `01日00:00` -> Jan 1 next year).
            if day > fallbackDay.day + 15 {
                month -= 1
                if month == 0 {
                    month = 12
                    year -= 1
                }
            } else if fallbackDay.day > day + 15 {
                month += 1
                if month == 13 {
                    month = 1
                    year += 1
                }
            }
            if (1...CivilDate.daysInMonth(year: year, month: month)).contains(day) {
                let sec = (m.range(at: 4).location != NSNotFound ? Int(ns.substring(with: m.range(at: 4))) : nil) ?? 0
                let civil = CivilDate(year: year, month: month, day: day)
                let iso = makeShanghaiTimestamp(day: civil, hour: hour, minute: minute, second: min(59, max(0, sec))) ?? receivedAt
                return (civil, iso, true)
            }
        }

        if let m = monthDayOnlyRegex.firstMatch(in: text, range: full),
           let month = Int(ns.substring(with: m.range(at: 1))), (1...12).contains(month),
           let day = Int(ns.substring(with: m.range(at: 2))) {
            let year = inferYear(month: month, near: fallbackDay)
            if (1...CivilDate.daysInMonth(year: year, month: month)).contains(day) {
                let civil = CivilDate(year: year, month: month, day: day)
                let iso: String
                if civil == fallbackDay {
                    iso = receivedAt
                } else {
                    iso = makeShanghaiTimestamp(day: civil, hour: 12, minute: 0, second: 0) ?? receivedAt
                }
                return (civil, iso, false)
            }
        }

        if let m = timeOnlyRegex.firstMatch(in: text, range: full),
           let hour = Int(ns.substring(with: m.range(at: 1))), (0...23).contains(hour),
           let minute = Int(ns.substring(with: m.range(at: 2))), (0...59).contains(minute) {
            var resolvedDay = fallbackDay
            if let receivedDate = ISO8601Timestamp.date(from: receivedAt),
               let candidateISO = makeShanghaiTimestamp(day: fallbackDay, hour: hour, minute: minute, second: 0),
               let candidateDate = ISO8601Timestamp.date(from: candidateISO) {
                // Midnight rollback: SMS arriving at 00:00:10 with "23:59" belongs to the previous civil day.
                if candidateDate.timeIntervalSince(receivedDate) > 6 * 3600 {
                    resolvedDay = fallbackDay.addingDays(-1)
                } else if receivedDate.timeIntervalSince(candidateDate) > 23 * 3600 + 1800 {
                    // Symmetric tiny clock skew across midnight: 23:59:50 receiving "00:00".
                    resolvedDay = fallbackDay.addingDays(1)
                }
            }
            let iso = makeShanghaiTimestamp(day: resolvedDay, hour: hour, minute: minute, second: 0) ?? receivedAt
            return (resolvedDay, iso, true)
        }

        // Receipt time is not proof that the swipe occurred after a same-day signup or baseline.
        return (fallbackDay, receivedAt, false)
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
        // An inline credit-limit footer can leave punctuation attached to a structured merchant.
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "…。，,；;.").union(.whitespacesAndNewlines))
        guard trimmed.count >= 2 else { return nil }
        if trimmed.count > 24 {
            return String(trimmed.prefix(24))
        }
        return trimmed
    }
}
