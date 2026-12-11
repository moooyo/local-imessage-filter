import Foundation

/// Evaluates extracted `TransactionEvent`s against active spend campaigns, supporting
/// multi-campaign fan-out, wallet card resolution, rule filtering, idempotency, and refunds.
public enum TransactionCampaignMatcher {

    /// Matches a single transaction against all active campaigns and returns proposed progress updates.
    public static func match(
        transaction: TransactionEvent,
        against deals: [DealItem],
        userCards: [UserCard] = [],
        existingMatches: [TransactionMatchRecord] = [],
        rulesByDealID: [UUID: CampaignAutoMatchRules] = [:],
        mode: AutoProgressMode = .pendingConfirm
    ) -> [TransactionMatchProposal] {
        guard transaction.amount > 0 else { return [] }

        let canonicalTxnIssuer = IssuerRegistry.canonicalName(for: transaction.issuerName)
        let resolvedCard = resolveCard(
            issuerName: canonicalTxnIssuer,
            cardLast4: transaction.cardLast4,
            userCards: userCards
        )
        let effectiveCardKind: CardKind = {
            if let card = resolvedCard, card.cardKind != .unknown {
                return card.cardKind
            }
            return transaction.cardKind
        }()

        let calendar = Calendar.current
        var proposals: [TransactionMatchProposal] = []

        for deal in deals {
            guard deal.offerKind == .campaign,
                  !deal.isDeleted,
                  deal.status == .unused,
                  let campaign = deal.campaign else {
                continue
            }

            // Stage eligibility: debits only advance in-progress campaigns; refunds/reversals
            // can also roll back awaitingPayout campaigns before reward completion.
            switch transaction.direction {
            case .debit:
                guard campaign.stage == .inProgress else { continue }
            case .refund, .reversal:
                guard campaign.stage == .inProgress || campaign.stage == .awaitingPayout else { continue }
            }

            // Skip non-numeric / variable-ratio units (checklist and points).
            guard campaign.progressUnit == .cny
                    || campaign.progressUnit == .usd
                    || campaign.progressUnit == .count else {
                continue
            }

            let rules = rulesByDealID[deal.id] ?? campaign.autoMatchRules ?? CampaignAutoMatchRules()
            guard rules.enabled else { continue }

            // Active date & recurrence period window check.
            if let startTime = deal.startTime, transaction.transactionTime < startTime {
                continue
            }
            if let expireTime = deal.expireTime, transaction.transactionTime > expireTime {
                continue
            }
            let eventPeriodKey = campaign.recurrence.currentPeriodKey(date: transaction.transactionTime)
            guard !campaign.periodKey.isEmpty, eventPeriodKey == campaign.periodKey else {
                continue
            }

            // Weekday filter (e.g. Friday-only / Wednesday-only recurring campaigns).
            if !rules.allowedWeekdays.isEmpty {
                let weekday = calendar.component(.weekday, from: transaction.transactionTime)
                guard rules.allowedWeekdays.contains(weekday) else {
                    continue
                }
            }

            // Issuer / payment-channel / card-network alignment (enables multi-campaign fan-out).
            guard let alignmentReason = matchAlignmentReason(
                deal: deal,
                canonicalTxnIssuer: canonicalTxnIssuer,
                transaction: transaction,
                resolvedCard: resolvedCard
            ) else {
                continue
            }

            // Card last-4 filter.
            if !rules.allowedCardLast4s.isEmpty {
                guard let last4 = transaction.cardLast4,
                      rules.allowedCardLast4s.contains(last4) else {
                    continue
                }
            }

            // Card kind filter.
            if !rules.allowedCardKinds.isEmpty {
                guard effectiveCardKind != .unknown,
                      rules.allowedCardKinds.contains(effectiveCardKind) else {
                    continue
                }
            }

            // Card network filter.
            if !rules.allowedNetworks.isEmpty {
                guard let cardNetwork = resolvedCard?.network else { continue }
                let canonicalCardNetwork = IssuerRegistry.canonicalName(for: cardNetwork)
                let networkMatched = rules.allowedNetworks.contains {
                    IssuerRegistry.canonicalName(for: $0) == canonicalCardNetwork
                }
                guard networkMatched else { continue }
            }

            // Payment channel filter.
            if !rules.allowedChannels.isEmpty {
                guard rules.allowedChannels.contains(transaction.channel) else {
                    continue
                }
            }

            // Currency vs ProgressUnit filter.
            let txnCurrency = transaction.currency.uppercased()
            if let requiredCurrency = rules.requiredCurrency?.trimmingCharacters(in: .whitespacesAndNewlines),
               !requiredCurrency.isEmpty {
                guard txnCurrency == requiredCurrency.uppercased() else { continue }
            } else {
                switch campaign.progressUnit {
                case .cny:
                    guard txnCurrency == "CNY" else { continue }
                case .usd:
                    guard txnCurrency == "USD" else { continue }
                case .count, .points, .checklist:
                    break
                }
            }

            // Single-transaction min / max amount filters.
            if let minAmount = rules.minSingleAmount, transaction.amount < minAmount {
                continue
            }
            if let maxAmount = rules.maxSingleAmount, transaction.amount > maxAmount {
                continue
            }

            // Excluded merchant keywords filter.
            if !rules.excludedMerchantKeywords.isEmpty {
                let targetText = (transaction.merchantName ?? transaction.sanitizedSnippet).lowercased()
                let isExcluded = rules.excludedMerchantKeywords.contains { keyword in
                    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return !trimmed.isEmpty && targetText.contains(trimmed)
                }
                if isExcluded {
                    continue
                }
            }

            // Idempotency check against existing matches: (transactionID, dealID, periodKey) and dedupHash.
            let alreadyMatched = existingMatches.contains { record in
                guard record.dealID == deal.id && record.periodKey == eventPeriodKey else {
                    return false
                }
                if record.transactionID == transaction.id {
                    return true
                }
                if let existingHash = record.transactionDedupHash,
                   !existingHash.isEmpty,
                   !transaction.dedupHash.isEmpty,
                   existingHash == transaction.dedupHash {
                    return true
                }
                return false
            }
            if alreadyMatched {
                continue
            }

            // Daily count cap (applies to positive debit transactions).
            if !transaction.direction.isNegative, let maxPerDay = rules.maxCountPerDay {
                let todayCount = existingMatches.filter { record in
                    record.dealID == deal.id
                        && record.periodKey == eventPeriodKey
                        && record.deltaValue > 0
                        && (record.status == .applied || record.status == .pendingConfirm)
                        && calendar.isDate(record.matchedAt, inSameDayAs: transaction.transactionTime)
                }.count
                if todayCount >= maxPerDay {
                    continue
                }
            }

            // Signed delta computation.
            let magnitude: Double = switch campaign.progressUnit {
            case .cny, .usd: transaction.amount
            case .count: 1.0
            case .points, .checklist: 0.0
            }
            guard magnitude > 0 else { continue }

            let deltaValue = transaction.direction.isNegative ? -magnitude : magnitude

            // Determine recommended status according to AutoProgressMode, per-campaign rules, and safety guards.
            let recommendedStatus: TransactionMatchStatus = {
                // Restricted-merchant / MCC-gated campaigns ALWAYS require explicit user confirmation.
                if rules.requiresManualConfirm {
                    return .pendingConfirm
                }
                let allowAutoApply = (mode == .autoApply || rules.autoApply)
                guard allowAutoApply && transaction.confidence >= 0.90 else {
                    return .pendingConfirm
                }
                if transaction.direction.isNegative {
                    let hasPriorAppliedDebit = existingMatches.contains {
                        $0.dealID == deal.id
                            && $0.periodKey == eventPeriodKey
                            && $0.status == .applied
                            && $0.deltaValue > 0
                    }
                    if campaign.currentValue <= 0 && !hasPriorAppliedDebit {
                        return .pendingConfirm
                    }
                }
                return .applied
            }()

            proposals.append(
                TransactionMatchProposal(
                    transaction: transaction,
                    dealID: deal.id,
                    periodKey: eventPeriodKey,
                    deltaValue: deltaValue,
                    unit: campaign.progressUnit,
                    recommendedStatus: recommendedStatus,
                    resolvedCard: resolvedCard,
                    reason: alignmentReason
                )
            )
        }

        return proposals
    }

    /// Applies a matched transaction proposal to a campaign deal, updating `currentValue`,
    /// transitioning `stage` forward or backward across `effectiveTarget`, and prepending an auditable `ProgressEntry`.
    @discardableResult
    public static func applyMatch(
        _ proposal: TransactionMatchProposal,
        to deal: inout DealItem
    ) -> ProgressEntry {
        var campaign = deal.campaign ?? CampaignDetails(progressUnit: proposal.unit)

        let updatedValue = max(0, campaign.currentValue + proposal.deltaValue)
        campaign.currentValue = updatedValue

        let target = campaign.effectiveTarget
        if target > 0 {
            if proposal.deltaValue > 0,
               updatedValue >= target,
               campaign.stage == .inProgress {
                campaign.stage = .awaitingPayout
            } else if proposal.deltaValue < 0,
                      updatedValue < target,
                      campaign.stage == .awaitingPayout {
                campaign.stage = .inProgress
            }
        }

        var noteParts: [String] = []
        if proposal.transaction.direction.isNegative {
            noteParts.append(proposal.transaction.direction.displayName)
        }
        noteParts.append(proposal.transaction.issuerName)
        if let last4 = proposal.transaction.cardLast4 {
            noteParts.append("*\(last4)")
        }
        if proposal.transaction.channel != .unknown {
            noteParts.append(proposal.transaction.channel.displayName)
        }
        if let merchant = proposal.transaction.merchantName, !merchant.isEmpty {
            noteParts.append(merchant)
        }

        let sourceLabel = proposal.deltaValue < 0 ? "自动冲正" : "自动入账"
        let entry = ProgressEntry(
            timestamp: proposal.transaction.transactionTime,
            valueAfter: updatedValue,
            delta: proposal.deltaValue,
            note: noteParts.joined(separator: " · "),
            sourceLabel: sourceLabel,
            transactionEventID: proposal.transaction.id
        )

        campaign.progressHistory.insert(entry, at: 0)
        deal.campaign = campaign
        deal.updatedAt = Date()

        return entry
    }

    /// Applies a confirmed `TransactionMatchRecord` (or negative revert delta) to a campaign deal.
    @discardableResult
    public static func applyDelta(
        deltaValue: Double,
        unit: ProgressUnit,
        timestamp: Date = Date(),
        note: String,
        sourceLabel: String,
        transactionEventID: UUID?,
        to deal: inout DealItem
    ) -> ProgressEntry {
        var campaign = deal.campaign ?? CampaignDetails(progressUnit: unit)
        let updatedValue = max(0, campaign.currentValue + deltaValue)
        campaign.currentValue = updatedValue

        let target = campaign.effectiveTarget
        if target > 0 {
            if deltaValue > 0, updatedValue >= target, campaign.stage == .inProgress {
                campaign.stage = .awaitingPayout
            } else if deltaValue < 0, updatedValue < target, campaign.stage == .awaitingPayout {
                campaign.stage = .inProgress
            }
        }

        let entry = ProgressEntry(
            timestamp: timestamp,
            valueAfter: updatedValue,
            delta: deltaValue,
            note: note,
            sourceLabel: sourceLabel,
            transactionEventID: transactionEventID
        )
        campaign.progressHistory.insert(entry, at: 0)
        deal.campaign = campaign
        deal.updatedAt = Date()
        return entry
    }

    /// Deterministically pre-populates `CampaignAutoMatchRules` from raw campaign text & extracted conditions
    /// (weekdays, payment channels, card kind, currency, min single-txn amount, and merchant-restriction guard).
    public static func inferDefaultRules(
        from sourceText: String,
        conditions: [String] = [],
        progressUnit: ProgressUnit
    ) -> CampaignAutoMatchRules {
        let combined = ([sourceText] + conditions).joined(separator: "\n")
        var rules = CampaignAutoMatchRules(enabled: true, autoApply: false, requiresManualConfirm: false)

        // 1. Weekday constraints (Gregorian: 1=Sun, 2=Mon, ..., 6=Fri, 7=Sat).
        let weekdayMap: [(cues: [String], day: Int)] = [
            (["每周日", "周日", "星期日", "星期天"], 1),
            (["每周一", "周一", "星期一"], 2),
            (["每周二", "周二", "星期二"], 3),
            (["每周三", "周三", "星期三"], 4),
            (["每周四", "周四", "星期四"], 5),
            (["每周五", "周五", "星期五"], 6),
            (["每周六", "周六", "星期六"], 7)
        ]
        for entry in weekdayMap where entry.cues.contains(where: { combined.contains($0) }) {
            rules.allowedWeekdays.insert(entry.day)
        }
        if combined.contains("周末") {
            rules.allowedWeekdays.insert(1)
            rules.allowedWeekdays.insert(7)
        }

        // 2. Payment channel constraints (only when explicitly required as spend channel).
        if combined.range(of: #"(微信支付|使用微信|微信快捷|微信消费)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.wechatPay)
        }
        if combined.range(of: #"(支付宝支付|使用支付宝|支付宝快捷|支付宝消费)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.alipay)
        }
        if combined.range(of: #"(云闪付|银联二维码|银联闪付)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.unionPay)
        }
        if combined.range(of: #"(Apple\s*Pay|苹果支付)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            rules.allowedChannels.insert(.applePay)
        }

        // 3. Card kind constraints.
        let mentionsCredit = combined.contains("信用卡") || combined.contains("贷记卡")
        let mentionsDebit = combined.contains("借记卡") || combined.contains("储蓄卡")
        if mentionsCredit && !mentionsDebit {
            rules.allowedCardKinds.insert(.credit)
        } else if mentionsDebit && !mentionsCredit {
            rules.allowedCardKinds.insert(.debit)
        }

        // 4. Currency constraints.
        if progressUnit == .usd || combined.contains("美元") || combined.contains("USD") || combined.contains("境外") {
            if progressUnit == .usd {
                rules.requiredCurrency = "USD"
            }
        }

        // 5. Minimum single-transaction amount (e.g., "单笔满18元", "单笔消费满100元").
        if let regex = try? NSRegularExpression(
            pattern: #"单笔(?:消费|支付|交易|实付)?(?:满|达|不低于|≥|>=)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:元|美元|USD)?"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
            if let match = regex.firstMatch(in: combined, range: range),
               let numRange = Range(match.range(at: 1), in: combined) {
                let numStr = String(combined[numRange]).replacingOccurrences(of: ",", with: "")
                if let val = Double(numStr), val > 0 {
                    rules.minSingleAmount = val
                }
            }
        }

        // 6. Daily count cap (e.g., "每日限1笔", "每天最多计2笔").
        if let regex = try? NSRegularExpression(
            pattern: #"每[日天](?:最多|限|仅限|至多)(?:计|享|参与)?\s*(\d{1,2})\s*[笔次]"#
        ) {
            let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
            if let match = regex.firstMatch(in: combined, range: range),
               let numRange = Range(match.range(at: 1), in: combined),
               let cap = Int(combined[numRange]), cap > 0 {
                rules.maxCountPerDay = cap
            }
        }

        // 7. Restricted merchant / MCC whitelist cue -> force manual confirmation so SMS never over-counts.
        let hasRestrictedMerchantCue = combined.range(
            of: #"(指定商户|指定超市|指定加油|指定门店|指定餐饮|指定商圈|指定渠道|指定线上|指定线下|合作商户|活动商户|精选商户|部分商户)"#,
            options: .regularExpression
        ) != nil
        if hasRestrictedMerchantCue {
            rules.requiresManualConfirm = true
        }

        return rules
    }

    // MARK: - Helpers

    private static func resolveCard(
        issuerName: String,
        cardLast4: String?,
        userCards: [UserCard]
    ) -> UserCard? {
        guard let last4 = cardLast4, !last4.isEmpty else { return nil }
        let activeCards = userCards.filter(\.isActive)

        if let exact = activeCards.first(where: {
            $0.cardLast4 == last4 && IssuerRegistry.canonicalName(for: $0.issuerName) == issuerName
        }) {
            return exact
        }

        // If the SMS only carried a payment platform issuer name, allow unique last-4 lookup.
        let last4Matches = activeCards.filter { $0.cardLast4 == last4 }
        if last4Matches.count == 1 {
            return last4Matches[0]
        }

        return nil
    }

    private static func matchAlignmentReason(
        deal: DealItem,
        canonicalTxnIssuer: String,
        transaction: TransactionEvent,
        resolvedCard: UserCard?
    ) -> String? {
        let canonicalDealIssuer = IssuerRegistry.canonicalName(for: deal.issuerName)
        let cardTag = transaction.cardLast4.map { " (*\($0))" } ?? ""

        switch deal.domain {
        case .bank:
            if canonicalDealIssuer == canonicalTxnIssuer {
                return "Matched bank issuer \(canonicalDealIssuer)\(cardTag)"
            }
            return nil

        case .payment:
            if canonicalDealIssuer == canonicalTxnIssuer {
                return "Matched payment issuer \(canonicalDealIssuer)"
            }
            if let channelIssuer = transaction.channel.canonicalPaymentIssuerName,
               IssuerRegistry.canonicalName(for: channelIssuer) == canonicalDealIssuer {
                return "Matched payment channel \(transaction.channel.rawValue) for \(canonicalDealIssuer)"
            }
            return nil

        case .cardNetwork:
            guard let rawNetwork = resolvedCard?.network, !rawNetwork.isEmpty else {
                return nil
            }
            let canonicalCardNetwork = IssuerRegistry.canonicalName(for: rawNetwork)
            if canonicalCardNetwork == canonicalDealIssuer {
                return "Matched card network \(canonicalDealIssuer) via \(resolvedCard?.issuerName ?? canonicalTxnIssuer)\(cardTag)"
            }
            return nil

        case .airline:
            if canonicalDealIssuer == canonicalTxnIssuer {
                return "Matched airline issuer \(canonicalDealIssuer)\(cardTag)"
            }
            return nil
        }
    }
}
