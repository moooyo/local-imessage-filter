import Foundation

/// Pure, deterministic zero-LLM compiler translating offer metadata and source text into a
/// structured `OfferRuleSpec` condition AST.
public enum OfferConditionCompiler {
    // MARK: - Precompiled Regexes

    private static let capStripRegex = try! NSRegularExpression(
        pattern: #"(?:每人|每位|每户|每卡|活动期间|每[周月日])?限(?:参与|领|领取|享|兑|兑换|购|用|获赠)\s*\d+\s*[次笔份张]"#
    )
    private static let countCapRegex = try! NSRegularExpression(
        pattern: #"(活动期间|每人每[周月日]|每卡每[周月日]|单[周月日]|每[周月日]|每人|每位|每户|每卡)?\s*(?:每人|每位|每户|每卡)?\s*(?:最多|至多|限)(?:参与|领|领取|享|兑|兑换|购|用|获赠|享优惠)\s*(\d+)\s*[次笔份张]"#
    )
    private static let maxRewardCapRegex = try! NSRegularExpression(
        pattern: #"(活动期间|每[周月日]|单[周月日]|每人|每户|每卡)?\s*(?:封顶|最高(?:可)?(?:返现|返|减|立减|享|获赠|赠|送|抵扣|优惠)|上限|至高(?:返现|返|减|立减|享|赠|送))\s*(\d[\d,]*(?:\.\d+)?)\s*(?:元|人民币|RMB|CNY|美元|USD|港币|HKD)?"#,
        options: [.caseInsensitive]
    )
    private static let minPerTxRegex = try! NSRegularExpression(
        pattern: #"(?:单笔|每笔|單筆|每筆)\s*(?:消费|消費|支付|刷卡|实付|實付|交易|签账|簽賬)?\s*(?:满|滿|达|達|需满|须满|不低于|>=|≥)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:元|人民币|RMB|CNY)?"#,
        options: [.caseInsensitive]
    )
    private static let countTargetRegex = try! NSRegularExpression(
        pattern: #"(?:累计|支付|消费|刷卡|交易|乘坐|搭乘|实飞|飞行|飞|打卡|签到|达标|满|达)\s*(?:满|达)?\s*(\d{1,3})\s*(笔|次|个?航段)"#
    )
    private static let mileageTargetRegex = try! NSRegularExpression(
        pattern: #"(?:刷卡|消费|乘机|飞行|定级)?(?:累计|满|达)\s*(?:满|达)?\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?\s*(?:公里|定级里程|消费里程|里程|积分|积点)"#
    )
    private static let spendTargetRegex = try! NSRegularExpression(
        pattern: #"(累计|单笔|每笔|單筆|每筆|累計)?(?:消费|消費|刷卡|刷|支付|签账|簽賬)?\s*(?:满|滿|达|達)\s*(?:(?:(HK\$|HKD\s*)(\d[\d,]*(?:\.\d+)?)\s*(万|萬)?)|(\d[\d,]*(?:\.\d+)?)\s*(万|萬)?\s*(元|人民币|RMB|CNY|港币|港元|港幣|HKD|美元|USD)|(\d{3,}[\d,]*(?:\.\d+)?)\s*(万|萬)?(?=\s*(?:给|送|赠|返|立减|直接送|直接返|即送|即返)))"#,
        options: [.caseInsensitive]
    )
    private static let engSpendTargetRegex = try! NSRegularExpression(
        pattern: #"\b(?:spend|purchase|charge)\s+(?:(?:(?:a\s+)?(?:cumulative|total(?:\s+of)?)|at\s+least|over|more\s+than)\s+)?(?:(\$|USD\s*|US\$\s*|¥|CNY\s*|RMB\s*)(\d[\d,]*(?:\.\d+)?)(?:\s*(USD|CNY|RMB))?|(\d[\d,]*(?:\.\d+)?)\s*(USD|CNY|RMB)\b)"#,
        options: [.caseInsensitive]
    )
    private static let trailingRewardRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:即可|可|直接|即)?\s*(?:获赠|赠送|赠|送|返现|返|给|享|领|领取|得|立减|奖励)\s*([^\n，,。；;、/或]{2,28})"#
    )
    private static let voucherTierRegex = try! NSRegularExpression(
        pattern: #"满\s*(\d[\d,]*(?:\.\d+)?)\s*元?\s*(?:可用|可|即可|直接)?\s*(?:立减|直减|即减|减)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:元|块)?"#
    )
    private static let explicitMonthRangeRegex = try! NSRegularExpression(
        pattern: #"(?:(20\d{2})\s*[年\-/.]\s*)?(?<!\d)(1[0-2]|0?[1-9])\s*[-~～至到、]\s*(1[0-2]|0?[1-9])\s*月"#
    )
    private static let explicitMonthRegex = try! NSRegularExpression(
        pattern: #"(?:(20\d{2})\s*[年\-/.]\s*)?(1[0-2]|0?[1-9])\s*月"#
    )
    private static let wechatHeaderStripRegex = try! NSRegularExpression(
        pattern: #"(?:^【微信(?:群|订阅号|公众号)：[^\n]*\n?|\[微信[^\]]*\]|【微信[^】]*转发】)"#,
        options: [.anchorsMatchLines]
    )
    private static let enrollmentRegex = try! NSRegularExpression(
        pattern: #"(?:(?<!无需)(?<!不用)(?<!免)(?:报名|登记参与|需登记|先登记)|邀约|受邀|特邀|特约|\benroll\b|\bregister\b)"#,
        options: [.caseInsensitive]
    )
    private static let firstTxRegex = try! NSRegularExpression(
        pattern: #"(?:首刷|首次绑定|首次绑卡|新绑卡|首次消费|首次支付|新户专享|新客专享|首笔)"#
    )
    private static let weekdaySequenceRegex = try! NSRegularExpression(
        pattern: #"(?<!本)(?<!下)(?<!上)(?:每|逢)?(?:周|星期)([一二三四五六日天])((?:\s*[、,，和及至到\-~～]\s*(?:周|星期)?[一二三四五六日天])*)"#
    )
    private static let weekdayTailSegmentRegex = try! NSRegularExpression(
        pattern: #"([、,，和及至到\-~～])\s*(?:周|星期)?([一二三四五六日天])"#
    )
    private static let usdMentionRegex = try! NSRegularExpression(
        pattern: #"(?:美元|美金|USD|(?<!HK)\$)"#,
        options: [.caseInsensitive]
    )
    private static let hkdMentionRegex = try! NSRegularExpression(
        pattern: #"(?:HK\$|HKD|港币|港元|港幣)"#,
        options: [.caseInsensitive]
    )
    private static let cnyMentionRegex = try! NSRegularExpression(
        pattern: #"(?:\d[\d,]*(?:\.\d+)?\s*元|人民币|RMB|CNY|¥)"#,
        options: [.caseInsensitive]
    )

    private static let knownCardTiers: [String] = [
        "白金卡", "钻石卡", "黑金卡", "黑卡", "无限卡"
    ]

    private static let knownEnrollmentChannels: [String] = [
        "掌上生活", "买单吧", "动卡空间", "发现精彩", "缤纷生活",
        "云闪付", "手机银行", "微信公众号", "官微", "小程序"
    ]

    private static let knownMerchants: [String] = [
        "星巴克", "瑞幸", "肯德基", "麦当劳", "滴滴", "高德",
        "京东", "美团", "饿了么", "拼多多", "淘宝", "天猫",
        "盒马", "山姆", "沃尔玛", "中石化", "中石油",
        "携程", "飞猪", "12306", "奈雪", "喜茶"
    ]

    // MARK: - Public Entry Points

    /// Compiles an `ActiveDealContextCard` into an `OfferRuleSpec` using deterministic-first precedence:
    /// prefers deterministic extraction from `"\(card.title) \(card.benefitSummary)"`, falling back to
    /// `(card.targetValue, card.progressUnit)`.
    public static func compile(
        from card: ActiveDealContextCard,
        receivedAt: Date = Date()
    ) -> OfferRuleSpec {
        compileInternal(
            offerKind: card.offerKind,
            issuerName: card.issuerName,
            title: card.title,
            benefitSummary: card.benefitSummary,
            regionScope: card.regionScope,
            conditions: [],
            periodKey: card.periodKey,
            expireDateISO: card.expireDateISO,
            fallbackTargetValue: card.targetValue,
            fallbackProgressUnit: card.progressUnit,
            sourceText: "",
            receivedAt: receivedAt,
            domainHint: card.domain
        )
    }

    /// Compiles a persisted `DealItem` into an `OfferRuleSpec`.
    public static func compile(
        from deal: DealItem,
        receivedAt: Date = Date()
    ) -> OfferRuleSpec {
        let expireDateISO = deal.expireTime.map { formatISODate($0) }
        let isMultiBundle = deal.rawText.contains("（同发送者连续消息：")
        let source = isMultiBundle
            ? ""
            : [deal.rawText, deal.ocrText].filter { !$0.isEmpty }.joined(separator: "\n")

        let effectivePeriodKey: String? = {
            if let pk = deal.campaign?.periodKey, OfferRuleSpec.normalizeMonthlyPeriodKey(pk) != nil {
                return pk
            }
            let anchorYear = resolveYearAnchor(expireDateISO: expireDateISO, receivedAt: receivedAt)
            let hintMonths = extractMentionedPeriods(
                from: "\(deal.title) \(deal.benefitSummary)",
                anchorYear: anchorYear
            )
            return hintMonths.count == 1 ? hintMonths.first : deal.campaign?.periodKey
        }()

        return compileInternal(
            offerKind: deal.offerKind,
            issuerName: deal.issuerName,
            title: deal.title,
            benefitSummary: deal.benefitSummary,
            regionScope: deal.regionScope,
            conditions: deal.conditions,
            periodKey: effectivePeriodKey,
            expireDateISO: expireDateISO,
            fallbackTargetValue: deal.campaign?.effectiveTarget,
            fallbackProgressUnit: deal.campaign?.progressUnit,
            sourceText: source,
            receivedAt: receivedAt,
            domainHint: deal.domain
        )
    }

    /// Compiles raw offer metadata and source text into a deterministic `OfferRuleSpec`.
    public static func compile(
        offerKind: OfferKind,
        issuerName: String,
        title: String,
        benefitSummary: String = "",
        regionScope: String = "",
        conditions: [String] = [],
        periodKey: String? = nil,
        expireDateISO: String? = nil,
        fallbackTargetValue: Double? = nil,
        fallbackProgressUnit: ProgressUnit? = nil,
        sourceText: String = "",
        receivedAt: Date = Date()
    ) -> OfferRuleSpec {
        compileInternal(
            offerKind: offerKind,
            issuerName: issuerName,
            title: title,
            benefitSummary: benefitSummary,
            regionScope: regionScope,
            conditions: conditions,
            periodKey: periodKey,
            expireDateISO: expireDateISO,
            fallbackTargetValue: fallbackTargetValue,
            fallbackProgressUnit: fallbackProgressUnit,
            sourceText: sourceText,
            receivedAt: receivedAt,
            domainHint: nil
        )
    }

    // MARK: - Core Compilation

    private static func compileInternal(
        offerKind: OfferKind,
        issuerName: String,
        title: String,
        benefitSummary: String,
        regionScope: String,
        conditions: [String],
        periodKey: String?,
        expireDateISO: String?,
        fallbackTargetValue: Double?,
        fallbackProgressUnit: ProgressUnit?,
        sourceText: String,
        receivedAt: Date,
        domainHint: DealDomain?
    ) -> OfferRuleSpec {
        let titleAndBenefit = [title, benefitSummary]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let conditionsJoined = conditions
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let combinedText = [title, benefitSummary, conditionsJoined, sourceText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let channelScanText = stripWeChatSourceHeaders(in: combinedText)

        var predicates: [ConditionPredicate] = []

        // 1. Region scope (omitted when national)
        let resolvedRegion = RegionExtractor.resolve(
            modelSuggested: regionScope.isEmpty ? nil : regionScope,
            issuerName: issuerName,
            title: title,
            benefitSummary: benefitSummary,
            conditions: conditions,
            rawText: sourceText,
            ocrText: ""
        )
        if resolvedRegion != RegionExtractor.nationalScope {
            predicates.append(.region(resolvedRegion))
        }

        // 2. Card kind (debit vs credit)
        if let cardKind = extractCardKind(from: combinedText) {
            predicates.append(.cardKind(cardKind))
        }

        // 3. Card tiers
        for tier in extractCardTiers(from: combinedText) {
            predicates.append(.cardTier(tier))
        }

        // 4. Payment channels
        let channels = extractPaymentChannels(from: channelScanText)
        if !channels.isEmpty {
            predicates.append(.paymentChannel(channels))
        }

        // 5. Explicit merchants
        for merchant in extractMerchants(from: combinedText) {
            predicates.append(.merchant(merchant))
        }

        // 6. Time window (period key, mentioned periods, weekdays)
        let receivedYear = Calendar(identifier: .gregorian).component(.year, from: receivedAt)
        let hintYearAnchor = resolveYearAnchor(expireDateISO: expireDateISO, receivedAt: receivedAt)

        let mentionedPeriods: Set<String> = {
            if !sourceText.isEmpty {
                return extractMentionedPeriods(from: sourceText, anchorYear: receivedYear)
            }
            return extractMentionedPeriods(from: titleAndBenefit, anchorYear: hintYearAnchor)
        }()

        let resolvedPeriodKey: String? = {
            if let normalized = OfferRuleSpec.normalizeMonthlyPeriodKey(periodKey) {
                return normalized
            }
            if sourceText.isEmpty && !titleAndBenefit.isEmpty {
                let hintMonths = extractMentionedPeriods(from: titleAndBenefit, anchorYear: hintYearAnchor)
                if hintMonths.count == 1 {
                    return hintMonths.first
                }
            }
            return nil
        }()

        let weekdays = extractWeekdays(from: combinedText)
        let timeWindow = TimeWindowConstraint(
            periodKey: resolvedPeriodKey,
            mentionedPeriods: mentionedPeriods,
            weekdays: weekdays
        )
        if !timeWindow.isEmpty {
            predicates.append(.timeWindow(timeWindow))
        }

        // 7. Enrollment requirement
        if let enrollment = extractEnrollment(from: combinedText) {
            predicates.append(.requiresEnrollment(channel: enrollment.channel))
        }

        // 8. First transaction / new bind
        if hasMatch(firstTxRegex, in: combinedText) {
            predicates.append(.firstTransactionOrNewBind)
        }

        let eligibility: ConditionNode = {
            switch predicates.count {
            case 0: return .empty
            case 1: return .predicate(predicates[0])
            default: return .all(predicates.map { .predicate($0) })
            }
        }()

        // 9. Deterministic-first goal extraction
        // Priority: sourceText -> "\(title) \(benefitSummary)" -> conditions -> fallback (targetValue, progressUnit)
        let goals: [GoalClause] = {
            if !sourceText.isEmpty {
                let parsed = extractDeterministicGoals(from: sourceText)
                if !parsed.isEmpty { return parsed }
            }
            if !titleAndBenefit.isEmpty {
                let parsed = extractDeterministicGoals(from: titleAndBenefit)
                if !parsed.isEmpty { return parsed }
            }
            if !conditionsJoined.isEmpty {
                let parsed = extractDeterministicGoals(from: conditionsJoined)
                if !parsed.isEmpty { return parsed }
            }
            if let fallbackVal = fallbackTargetValue,
               fallbackVal.isFinite,
               fallbackVal > 0,
               let fallbackUnit = fallbackProgressUnit,
               let fallbackGoal = makeFallbackGoal(
                   value: fallbackVal,
                   unit: fallbackUnit,
                   domainHint: domainHint,
                   textHint: combinedText
               ) {
                return [fallbackGoal]
            }
            return []
        }()

        // 10. Instant voucher tiers (`.reward` offers)
        let voucherTiers = extractVoucherTiers(from: combinedText)

        // 11. Participation & reward caps
        let caps = extractCaps(from: combinedText)

        // 12. Mentioned currencies (grounded primarily in sourceText when present)
        let currencyProbe = !sourceText.isEmpty ? sourceText : titleAndBenefit
        var mentionedCurrencies = extractMentionedCurrencies(from: currencyProbe)
        if fallbackProgressUnit == .usd {
            mentionedCurrencies.insert(.usd)
        } else if fallbackProgressUnit == .cny && mentionedCurrencies.isEmpty {
            mentionedCurrencies.insert(.cny)
        }

        return OfferRuleSpec(
            schemaVersion: OfferRuleSpec.currentSchemaVersion,
            offerKind: offerKind,
            eligibility: eligibility,
            goals: goals,
            voucherTiers: voucherTiers,
            caps: caps,
            mentionedCurrencies: mentionedCurrencies
        )
    }

    // MARK: - Deterministic Extractors

    private static func extractCardKind(from text: String) -> CardKindConstraint? {
        guard !text.isEmpty else { return nil }
        let hasDebit = text.contains("借记卡") || text.contains("储蓄卡")
        let hasCredit = text.contains("信用卡") || text.contains("贷记卡")
        if hasDebit && !hasCredit { return .debit }
        if hasCredit && !hasDebit { return .credit }
        return nil
    }

    private static func extractCardTiers(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var matched: [String] = []
        for tier in knownCardTiers {
            if tier == "黑卡" && matched.contains("黑金卡") {
                continue
            }
            if text.contains(tier) {
                matched.append(tier)
            }
        }
        return matched
    }

    private static func extractPaymentChannels(from text: String) -> Set<PaymentChannelKind> {
        guard !text.isEmpty else { return [] }
        var channels: Set<PaymentChannelKind> = []
        let lowered = text.lowercased()

        if text.contains("微信") {
            channels.insert(.wechatPay)
        }
        if text.contains("支付宝") || lowered.contains("alipay") {
            channels.insert(.alipay)
        }
        if text.contains("云闪付") || text.contains("银联扫码") || text.contains("银联二维码") || lowered.contains("unionpay") {
            channels.insert(.unionPay)
        }
        if lowered.contains("apple pay") || lowered.contains("applepay") {
            channels.insert(.applePay)
        }
        if text.contains("京东") {
            channels.insert(.jdPay)
        }
        if text.contains("美团") {
            channels.insert(.meituanPay)
        }
        if text.contains("境外") || text.contains("海外") || text.contains("跨境") || text.contains("出境") {
            channels.insert(.crossBorder)
        }
        if text.contains("线下扫码") || text.contains("扫码支付") || text.contains("门店扫码") || text.contains("被扫") || text.contains("主扫") {
            channels.insert(.offlineScan)
        }
        if lowered.contains("pos") || text.contains("线下刷卡") || text.contains("挥卡") || text.contains("拍卡") {
            channels.insert(.pos)
        }
        return channels
    }

    private static func extractMerchants(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return knownMerchants.filter { text.contains($0) }
    }

    private static func extractEnrollment(from text: String) -> (required: Bool, channel: String?)? {
        guard !text.isEmpty, hasMatch(enrollmentRegex, in: text) else { return nil }
        let channel = knownEnrollmentChannels.first { text.contains($0) }
        return (true, channel)
    }

    private static func extractWeekdays(from text: String) -> Set<Int> {
        guard !text.isEmpty else { return [] }
        var days: Set<Int> = []

        if text.contains("周末") {
            days.insert(6)
            days.insert(7)
        }
        if text.contains("工作日") {
            days.formUnion(1...5)
        }

        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in weekdaySequenceRegex.matches(in: text, range: nsRange) {
            guard let firstRange = Range(match.range(at: 1), in: text),
                  var lastDay = chineseWeekdayNumber(String(text[firstRange])) else {
                continue
            }
            days.insert(lastDay)

            if match.range(at: 2).location != NSNotFound,
               let tailRange = Range(match.range(at: 2), in: text) {
                let tail = String(text[tailRange])
                let tailNS = NSRange(tail.startIndex..<tail.endIndex, in: tail)
                for seg in weekdayTailSegmentRegex.matches(in: tail, range: tailNS) {
                    guard let sepRange = Range(seg.range(at: 1), in: tail),
                          let dayRange = Range(seg.range(at: 2), in: tail),
                          let nextDay = chineseWeekdayNumber(String(tail[dayRange])) else {
                        continue
                    }
                    let sep = String(tail[sepRange])
                    if (sep == "至" || sep == "到" || sep == "-" || sep == "~" || sep == "～") && nextDay >= lastDay {
                        days.formUnion(lastDay...nextDay)
                    } else {
                        days.insert(nextDay)
                    }
                    lastDay = nextDay
                }
            }
        }
        return days
    }

    private static func chineseWeekdayNumber(_ token: String) -> Int? {
        switch token {
        case "一": return 1
        case "二": return 2
        case "三": return 3
        case "四": return 4
        case "五": return 5
        case "六": return 6
        case "日", "天": return 7
        default: return nil
        }
    }

    /// Extracts all explicit normalized `YYYY-MM` months from `text`, supporting both single months
    /// (`8月`, `2027年1月`) and shorthand month ranges (`9-10月`, `2026年8-10月`).
    internal static func extractMentionedPeriods(from text: String, anchorYear: Int) -> Set<String> {
        guard !text.isEmpty else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var periods: Set<String> = []

        // 1. Shorthand month ranges/lists (e.g., "9-10月", "2026年8至10月", "9、10月")
        for m in explicitMonthRangeRegex.matches(in: text, range: nsRange) {
            let year: Int = {
                if m.range(at: 1).location != NSNotFound,
                   let r1 = Range(m.range(at: 1), in: text),
                   let parsed = Int(text[r1]) {
                    return parsed
                }
                return anchorYear
            }()
            guard let rStart = Range(m.range(at: 2), in: text),
                  let rEnd = Range(m.range(at: 3), in: text),
                  let startMonth = Int(text[rStart]), (1...12).contains(startMonth),
                  let endMonth = Int(text[rEnd]), (1...12).contains(endMonth) else {
                continue
            }
            if endMonth >= startMonth {
                for month in startMonth...endMonth {
                    periods.insert(String(format: "%04d-%02d", year, month))
                }
            } else if startMonth >= 10 && endMonth <= 3 {
                // Cross-year shorthand like "12-1月"
                for month in startMonth...12 {
                    periods.insert(String(format: "%04d-%02d", year, month))
                }
                for month in 1...endMonth {
                    periods.insert(String(format: "%04d-%02d", year + 1, month))
                }
            } else {
                periods.insert(String(format: "%04d-%02d", year, startMonth))
                periods.insert(String(format: "%04d-%02d", year, endMonth))
            }
        }

        // 2. Explicit single months (e.g., "8月", "2027年1月", "2026-09月")
        for m in explicitMonthRegex.matches(in: text, range: nsRange) {
            let year: Int = {
                if m.range(at: 1).location != NSNotFound,
                   let r1 = Range(m.range(at: 1), in: text),
                   let parsed = Int(text[r1]) {
                    return parsed
                }
                return anchorYear
            }()
            if let r2 = Range(m.range(at: 2), in: text),
               let month = Int(text[r2]), (1...12).contains(month) {
                periods.insert(String(format: "%04d-%02d", year, month))
            }
        }

        return periods
    }

    /// Deterministically extracts structured `GoalClause`s following the exact priority order of
    /// `OfferCampaignParser.extractDeterministicCampaignTarget`:
    /// count/flight segments -> mileage/points -> Chinese/HKD/USD spend -> English spend.
    public static func extractDeterministicGoals(from text: String) -> [GoalClause] {
        guard !text.isEmpty else { return [] }

        // Strip participation-limit phrases ("每人限参与1次") so caps never masquerade as count targets.
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let cleanedText = capStripRegex.stringByReplacingMatches(in: text, range: fullRange, withTemplate: "")
        let nsRange = NSRange(cleanedText.startIndex..<cleanedText.endIndex, in: cleanedText)

        let minPerTx = extractMinPerTx(from: cleanedText)

        // 1. Explicit transaction / flight segment count targets
        var countBuckets: [Int64: GoalClause] = [:]
        var hasFlightSegment = false
        for match in countTargetRegex.matches(in: cleanedText, range: nsRange) {
            guard let numRange = Range(match.range(at: 1), in: cleanedText),
                  let unitRange = Range(match.range(at: 2), in: cleanedText),
                  let val = Double(cleanedText[numRange]),
                  let key = safeThresholdKey(val) else {
                continue
            }
            let unitStr = String(cleanedText[unitRange])
            if unitStr.contains("航段") {
                hasFlightSegment = true
            }
            let reward = extractTrailingReward(in: cleanedText, after: match.range)
            let metric: GoalMetric = unitStr.contains("航段") ? .flightSegment : .txCount
            mergeGoal(
                GoalClause(
                    metric: metric,
                    scope: .cumulative,
                    threshold: val,
                    currency: nil,
                    minPerTx: minPerTx,
                    rewardSummary: reward
                ),
                key: key,
                into: &countBuckets
            )
        }
        if !countBuckets.isEmpty {
            let finalMetric: GoalMetric = hasFlightSegment ? .flightSegment : .txCount
            return countBuckets.values
                .map { clause in
                    var updated = clause
                    updated.metric = finalMetric
                    return updated
                }
                .sorted { $0.threshold < $1.threshold }
        }

        // 2. Explicit mileage / points accumulation targets
        var mileageBuckets: [Int64: GoalClause] = [:]
        for match in mileageTargetRegex.matches(in: cleanedText, range: nsRange) {
            guard let numRange = Range(match.range(at: 1), in: cleanedText) else { continue }
            let rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
            guard var val = Double(rawNum), val.isFinite, val > 0 else { continue }
            if match.range(at: 2).location != NSNotFound,
               let multRange = Range(match.range(at: 2), in: cleanedText) {
                let mult = String(cleanedText[multRange])
                if mult == "万" { val *= 10_000 }
                else if mult == "千" { val *= 1_000 }
            }
            guard let key = safeThresholdKey(val) else { continue }
            let reward = extractTrailingReward(in: cleanedText, after: match.range)
            mergeGoal(
                GoalClause(
                    metric: .mileagePoints,
                    scope: .cumulative,
                    threshold: val,
                    currency: nil,
                    minPerTx: minPerTx,
                    rewardSummary: reward
                ),
                key: key,
                into: &mileageBuckets
            )
        }
        if !mileageBuckets.isEmpty {
            return mileageBuckets.values.sorted { $0.threshold < $1.threshold }
        }

        // 3. Explicit Chinese / HKD / USD / colloquial spend targets
        struct RawSpendMatch {
            let scope: GoalScope
            let value: Double
            let key: Int64
            let currency: GoalCurrency
            let reward: String?
        }
        var usdSpends: [RawSpendMatch] = []
        var nonUSDSpends: [RawSpendMatch] = []
        for match in spendTargetRegex.matches(in: cleanedText, range: nsRange) {
            let rawNum: String
            let hasWan: Bool
            let currency: GoalCurrency
            if match.range(at: 3).location != NSNotFound,
               let numRange = Range(match.range(at: 3), in: cleanedText) {
                rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                hasWan = match.range(at: 4).location != NSNotFound
                currency = .hkd
            } else if match.range(at: 5).location != NSNotFound,
                      let numRange = Range(match.range(at: 5), in: cleanedText),
                      let unitRange = Range(match.range(at: 7), in: cleanedText) {
                rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                hasWan = match.range(at: 6).location != NSNotFound
                let unitStr = String(cleanedText[unitRange]).lowercased()
                if unitStr.contains("usd") || unitStr.contains("美元") {
                    currency = .usd
                } else if unitStr.contains("hkd") || unitStr.contains("港") {
                    currency = .hkd
                } else {
                    currency = .cny
                }
            } else if match.range(at: 8).location != NSNotFound,
                      let numRange = Range(match.range(at: 8), in: cleanedText) {
                rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                hasWan = match.range(at: 9).location != NSNotFound
                currency = .cny
            } else {
                continue
            }

            guard var val = Double(rawNum), val.isFinite, val > 0 else { continue }
            if hasWan { val *= 10_000 }
            guard let key = safeThresholdKey(val) else { continue }

            let scopeToken: String = (match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: cleanedText).map { String(cleanedText[$0]) }
                : nil) ?? ""
            let scope: GoalScope = (scopeToken == "单笔" || scopeToken == "每笔" || scopeToken == "單筆" || scopeToken == "每筆")
                ? .singleTx
                : .cumulative
            let reward = extractTrailingReward(in: cleanedText, after: match.range)
            let item = RawSpendMatch(scope: scope, value: val, key: key, currency: currency, reward: reward)
            if currency == .usd {
                usdSpends.append(item)
            } else {
                nonUSDSpends.append(item)
            }
        }

        let chosenSpends = !usdSpends.isEmpty ? usdSpends : nonUSDSpends
        if !chosenSpends.isEmpty {
            let hasCumulative = chosenSpends.contains { $0.scope == .cumulative }
            let filtered = hasCumulative ? chosenSpends.filter { $0.scope == .cumulative } : chosenSpends
            var spendBuckets: [Int64: GoalClause] = [:]
            for item in filtered {
                let effectiveMinPerTx: Double? = (item.scope == .cumulative && minPerTx.map { $0 < item.value } == true)
                    ? minPerTx
                    : nil
                mergeGoal(
                    GoalClause(
                        metric: .spend,
                        scope: item.scope,
                        threshold: item.value,
                        currency: item.currency,
                        minPerTx: effectiveMinPerTx,
                        rewardSummary: item.reward
                    ),
                    key: item.key,
                    into: &spendBuckets
                )
            }
            if !spendBuckets.isEmpty {
                return spendBuckets.values.sorted { $0.threshold < $1.threshold }
            }
        }

        // 4. English spend targets (e.g., "spend $800 USD", "spend 800 USD", "spend ¥3,000")
        var engUSDBuckets: [Int64: GoalClause] = [:]
        var engCNYBuckets: [Int64: GoalClause] = [:]
        for match in engSpendTargetRegex.matches(in: cleanedText, range: nsRange) {
            let rawNum: String
            let currHint: String
            if match.range(at: 2).location != NSNotFound,
               let currRange = Range(match.range(at: 1), in: cleanedText),
               let numRange = Range(match.range(at: 2), in: cleanedText) {
                rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                let prefix = String(cleanedText[currRange]).lowercased()
                let suffix = (match.range(at: 3).location != NSNotFound
                    ? Range(match.range(at: 3), in: cleanedText).map { String(cleanedText[$0]).lowercased() }
                    : nil) ?? ""
                currHint = "\(prefix) \(suffix)"
            } else if match.range(at: 4).location != NSNotFound,
                      let numRange = Range(match.range(at: 4), in: cleanedText),
                      let suffixRange = Range(match.range(at: 5), in: cleanedText) {
                rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                currHint = String(cleanedText[suffixRange]).lowercased()
            } else {
                continue
            }

            guard let val = Double(rawNum), let key = safeThresholdKey(val) else { continue }
            if currHint.contains("¥") || currHint.contains("cny") || currHint.contains("rmb") {
                mergeGoal(
                    GoalClause(metric: .spend, scope: .cumulative, threshold: val, currency: .cny),
                    key: key,
                    into: &engCNYBuckets
                )
            } else {
                mergeGoal(
                    GoalClause(metric: .spend, scope: .cumulative, threshold: val, currency: .usd),
                    key: key,
                    into: &engUSDBuckets
                )
            }
        }
        if !engUSDBuckets.isEmpty {
            return engUSDBuckets.values.sorted { $0.threshold < $1.threshold }
        }
        if !engCNYBuckets.isEmpty {
            return engCNYBuckets.values.sorted { $0.threshold < $1.threshold }
        }

        return []
    }

    private static func extractMinPerTx(from text: String) -> Double? {
        guard !text.isEmpty else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = minPerTxRegex.firstMatch(in: text, range: nsRange),
              let numRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let raw = String(text[numRange]).replacingOccurrences(of: ",", with: "")
        guard let val = Double(raw), val.isFinite, val > 0, val <= 1_000_000_000 else { return nil }
        return val
    }

    private static func extractVoucherTiers(from text: String) -> [VoucherTierSpec] {
        guard !text.isEmpty else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var tiers: [VoucherTierSpec] = []
        var seen: Set<String> = []
        for match in voucherTierRegex.matches(in: text, range: nsRange) {
            guard let r1 = Range(match.range(at: 1), in: text),
                  let r2 = Range(match.range(at: 2), in: text),
                  let threshold = Double(text[r1].replacingOccurrences(of: ",", with: "")),
                  let discount = Double(text[r2].replacingOccurrences(of: ",", with: "")),
                  threshold.isFinite, discount.isFinite, threshold > 0, discount > 0 else {
                continue
            }
            let dedupKey = "\(threshold)-\(discount)"
            if seen.insert(dedupKey).inserted {
                tiers.append(VoucherTierSpec(threshold: threshold, discount: discount))
            }
        }
        return tiers
    }

    private static func extractCaps(from text: String) -> [CapConstraint] {
        guard !text.isEmpty else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var caps: [CapConstraint] = []
        var seen: Set<CapConstraint> = []

        for match in countCapRegex.matches(in: text, range: nsRange) {
            guard let numRange = Range(match.range(at: 2), in: text),
                  let count = Int(text[numRange]), count > 0 else {
                continue
            }
            let periodLabel: String? = match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: text).map { String(text[$0]) }
                : nil
            let cap = CapConstraint(limitCount: count, maxRewardAmount: nil, periodLabel: periodLabel)
            if seen.insert(cap).inserted {
                caps.append(cap)
            }
        }

        for match in maxRewardCapRegex.matches(in: text, range: nsRange) {
            guard let numRange = Range(match.range(at: 2), in: text),
                  let amount = Double(text[numRange].replacingOccurrences(of: ",", with: "")),
                  amount.isFinite, amount > 0, amount <= 1_000_000_000 else {
                continue
            }
            let periodLabel: String? = match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: text).map { String(text[$0]) }
                : nil
            let cap = CapConstraint(limitCount: nil, maxRewardAmount: amount, periodLabel: periodLabel)
            if seen.insert(cap).inserted {
                caps.append(cap)
            }
        }

        return caps
    }

    private static func extractMentionedCurrencies(from text: String) -> Set<GoalCurrency> {
        guard !text.isEmpty else { return [] }
        var currencies: Set<GoalCurrency> = []
        if hasMatch(usdMentionRegex, in: text) {
            currencies.insert(.usd)
        }
        if hasMatch(hkdMentionRegex, in: text) {
            currencies.insert(.hkd)
        }
        if hasMatch(cnyMentionRegex, in: text) {
            currencies.insert(.cny)
        }
        return currencies
    }

    private static func makeFallbackGoal(
        value: Double,
        unit: ProgressUnit,
        domainHint: DealDomain?,
        textHint: String
    ) -> GoalClause? {
        switch unit {
        case .cny:
            let curr: GoalCurrency = hasMatch(hkdMentionRegex, in: textHint) && !hasMatch(cnyMentionRegex, in: textHint)
                ? .hkd
                : .cny
            return GoalClause(metric: .spend, scope: .cumulative, threshold: value, currency: curr)
        case .usd:
            return GoalClause(metric: .spend, scope: .cumulative, threshold: value, currency: .usd)
        case .count:
            let isFlight = domainHint == .airline
                || textHint.contains("航段")
                || textHint.contains("飞满")
                || textHint.contains("实飞")
                || textHint.contains("乘机")
            return GoalClause(
                metric: isFlight ? .flightSegment : .txCount,
                scope: .cumulative,
                threshold: value,
                currency: nil
            )
        case .points:
            return GoalClause(metric: .mileagePoints, scope: .cumulative, threshold: value, currency: nil)
        case .checklist:
            return nil
        }
    }

    // MARK: - Private Utilities

    private static func stripWeChatSourceHeaders(in text: String) -> String {
        guard !text.isEmpty else { return "" }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return wechatHeaderStripRegex.stringByReplacingMatches(in: text, range: nsRange, withTemplate: "")
    }

    private static func extractTrailingReward(in text: String, after matchRange: NSRange) -> String? {
        let endLocation = matchRange.location + matchRange.length
        let utf16Count = text.utf16.count
        guard endLocation < utf16Count else { return nil }
        let tailNS = NSRange(location: endLocation, length: min(40, utf16Count - endLocation))
        guard let swiftRange = Range(tailNS, in: text) else { return nil }
        let tail = String(text[swiftRange])
        let localRange = NSRange(tail.startIndex..<tail.endIndex, in: tail)
        guard let rewardMatch = trailingRewardRegex.firstMatch(in: tail, range: localRange),
              let captureRange = Range(rewardMatch.range(at: 1), in: tail) else {
            return nil
        }
        let cleaned = String(tail[captureRange])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "！!。，,；;、/")))
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func mergeGoal(_ candidate: GoalClause, key: Int64, into map: inout [Int64: GoalClause]) {
        if let existing = map[key] {
            let existingRewardLen = existing.rewardSummary?.count ?? 0
            let candidateRewardLen = candidate.rewardSummary?.count ?? 0
            if candidateRewardLen > existingRewardLen {
                map[key] = candidate
            }
        } else {
            map[key] = candidate
        }
    }

    private static func safeThresholdKey(_ value: Double) -> Int64? {
        guard value.isFinite, value > 0, value <= 1_000_000_000 else { return nil }
        return Int64(value.rounded())
    }

    private static func resolveYearAnchor(expireDateISO: String?, receivedAt: Date) -> Int {
        if let iso = expireDateISO, iso.count >= 4, let year = Int(iso.prefix(4)), (2000...2099).contains(year) {
            return year
        }
        return Calendar(identifier: .gregorian).component(.year, from: receivedAt)
    }

    private static func formatISODate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: nsRange) != nil
    }
}
