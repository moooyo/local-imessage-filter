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
                  !deal.isEffectivelyExpired(now: transaction.transactionTime),
                  let campaignLifecycle = deal.campaignLifecycle,
                  let campaign = deal.campaign else {
                continue
            }

            // Lifecycle eligibility: debits only advance in-progress campaigns; refunds/reversals
            // can also roll back awaitingPayout campaigns before reward completion.
            switch transaction.direction {
            case .debit:
                guard campaignLifecycle == .inProgress else { continue }
            case .refund, .reversal:
                guard campaignLifecycle == .inProgress || campaignLifecycle == .awaitingPayout else { continue }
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
            let eventPeriodKey = CampaignCalendar.periodKey(
                for: campaign.recurrence,
                date: transaction.transactionTime,
                timeZoneID: campaign.timezoneID
            )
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

            // Card kind filter: reject explicit mismatches (e.g. debit card on credit-only campaign),
            // while allowing `.unknown` SMS card kind through as `.pendingConfirm` when no contradictory
            // card is registered for this issuer, avoiding silent drops on terse bank SMS.
            var forcePendingDueToAmbiguity = false
            if !rules.allowedCardKinds.isEmpty {
                if effectiveCardKind == .unknown {
                    let issuerCards = userCards.filter {
                        $0.isActive && IssuerRegistry.canonicalName(for: $0.issuerName) == canonicalTxnIssuer
                    }
                    let allContradictory = !issuerCards.isEmpty && issuerCards.allSatisfy {
                        $0.cardKind != .unknown && !rules.allowedCardKinds.contains($0.cardKind)
                    }
                    guard !allContradictory else { continue }
                    forcePendingDueToAmbiguity = true
                } else {
                    guard rules.allowedCardKinds.contains(effectiveCardKind) else { continue }
                }
            }

            // Multi-card ambiguity guard: if SMS omitted cardLast4 and the user owns 2+ active cards
            // with distinct last-4s at this issuer, never auto-apply without confirmation.
            if transaction.cardLast4 == nil {
                let activeLast4s = Set(
                    userCards
                        .filter { $0.isActive && IssuerRegistry.canonicalName(for: $0.issuerName) == canonicalTxnIssuer }
                        .map(\.cardLast4)
                        .filter { !$0.isEmpty }
                )
                if activeLast4s.count >= 2 {
                    forcePendingDueToAmbiguity = true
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

            // Structured Condition AST (Phase C) filter: automatically enforces weekday, cardKind,
            // paymentChannel, minPerTx, and unchecked enrollment guards when not explicitly overridden
            // by manual `CampaignAutoMatchRules`.
            var astNote: String?
            let astEval = deal.effectiveRuleSpec.evaluateTransaction(
                transaction,
                effectiveCardKind: effectiveCardKind,
                enrollmentCompleted: deal.enrollmentCompleted,
                skipWeekdayCheck: !rules.allowedWeekdays.isEmpty,
                skipCardKindCheck: !rules.allowedCardKinds.isEmpty,
                skipChannelCheck: !rules.allowedChannels.isEmpty,
                skipMinAmountCheck: rules.minSingleAmount != nil,
                calendar: calendar
            )
            switch astEval {
            case .rejected:
                continue
            case .matched(let needsManualConfirm, let note):
                if needsManualConfirm {
                    forcePendingDueToAmbiguity = true
                }
                astNote = note
            }

            // Idempotency check against existing matches: (transactionID, dealID, periodKey), dedupHash,
            // and 120s sliding-window same-delta guard (prevents cross-minute-boundary double counting
            // when a bank SMS at 14:01:59 and payment SMS at 14:02:01 straddle a fixed bucket).
            let expectedMagnitude: Double = switch campaign.progressUnit {
            case .cny, .usd: transaction.amount
            case .count: 1.0
            case .points, .checklist: 0.0
            }
            let expectedSignedDelta = transaction.direction.isNegative ? -expectedMagnitude : expectedMagnitude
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
                // Sliding-window cross-channel duplicate guard (only for exact same amount/sign within 120s)
                if campaign.progressUnit != .count,
                   abs(record.deltaValue - expectedSignedDelta) < 0.005,
                   abs(record.matchedAt.timeIntervalSince(transaction.transactionTime)) <= 120.0 {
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
            let magnitude = expectedMagnitude
            guard magnitude > 0 else { continue }

            let deltaValue = expectedSignedDelta

            // Determine recommended status according to AutoProgressMode, per-campaign rules, and safety guards.
            let recommendedStatus: TransactionMatchStatus = {
                // Restricted-merchant / MCC-gated campaigns or ambiguous card-kind/multi-card matches
                // ALWAYS require explicit user confirmation.
                if rules.requiresManualConfirm || forcePendingDueToAmbiguity {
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

            let fullReason: String = {
                if let astNote, !astNote.isEmpty {
                    return "\(alignmentReason)（\(astNote)）"
                }
                return alignmentReason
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
                    reason: fullReason
                )
            )
        }

        return proposals
    }

    /// Applies a matched transaction proposal to a campaign deal by appending a signed `.delta`
    /// `CampaignProgressEvent` and re-deriving progress and lifecycle cleanly.
    @discardableResult
    public static func applyMatch(
        _ proposal: TransactionMatchProposal,
        to deal: inout DealItem
    ) -> CampaignProgressEvent {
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
        let origin: ProgressEventOrigin = proposal.deltaValue < 0
            ? .transactionReversalDelta
            : .autoTransactionDelta
        return applyDelta(
            deltaValue: proposal.deltaValue,
            unit: proposal.unit,
            timestamp: proposal.transaction.transactionTime,
            note: noteParts.joined(separator: " · "),
            sourceLabel: sourceLabel,
            transactionEventID: proposal.transaction.id,
            origin: origin,
            to: &deal
        )
    }

    /// Applies a confirmed `TransactionMatchRecord` (or negative reversal delta) to a campaign deal
    /// by appending an immutable `.delta` `CampaignProgressEvent` and re-deriving progress + lifecycle.
    @discardableResult
    public static func applyDelta(
        deltaValue: Double,
        unit: ProgressUnit,
        timestamp: Date = Date(),
        note: String,
        sourceLabel: String,
        transactionEventID: UUID?,
        origin: ProgressEventOrigin? = nil,
        hlcTimestamp: String? = nil,
        to deal: inout DealItem
    ) -> CampaignProgressEvent {
        var campaign = deal.campaign ?? CampaignDetails(progressUnit: unit)
        let eventOrigin = origin ?? (deltaValue < 0 ? .transactionReversalDelta : .autoTransactionDelta)
        let resolvedHLC = hlcTimestamp ?? HybridLogicalClock.tick(
            previous: deal.hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: timestamp,
            nodeID: "local"
        ).encodedString

        let event = CampaignProgressEvent.delta(
            dealID: deal.id,
            periodKey: campaign.periodKey,
            signedDelta: deltaValue,
            effectiveAt: timestamp,
            origin: eventOrigin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            createdAt: timestamp,
            hlcTimestamp: resolvedHLC
        )
        campaign.progressEvents.insert(event, at: 0)
        let derived = campaign.recomputeDerivedProgress()

        let currentLifecycle = deal.campaignLifecycle ?? .inProgress
        let reconciled = CampaignProgressLedger.reconcileCampaignLifecycle(
            current: currentLifecycle,
            derived: derived
        )
        deal.lifecycle = .campaign(reconciled)
        deal.campaign = campaign
        deal.hlcTimestamp = resolvedHLC
        deal.updatedAt = Date()
        return event
    }

    /// Transitions pending transaction matches for `(dealID, periodKey)` at or before a screenshot
    /// checkpoint's `asOf` cutoff from `.pendingConfirm` to `.superseded`, preventing duplicate prompts.
    @discardableResult
    public static func supersedePendingMatches(
        in matches: inout [TransactionMatchRecord],
        dealID: UUID,
        periodKey: String,
        asOf cutoff: Date
    ) -> [UUID] {
        let normalizedCutoff = CampaignProgressEvent.truncateToWholeSecond(cutoff)
        var supersededIDs: [UUID] = []
        for idx in matches.indices {
            guard matches[idx].dealID == dealID,
                  matches[idx].periodKey == periodKey,
                  matches[idx].status == .pendingConfirm,
                  CampaignProgressEvent.truncateToWholeSecond(matches[idx].matchedAt) <= normalizedCutoff else {
                continue
            }
            matches[idx].status = .superseded
            supersededIDs.append(matches[idx].id)
        }
        return supersededIDs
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
        if combined.range(of: #"(京东支付|京东白条|使用京东支付)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.jdPay)
        }
        if combined.range(of: #"(美团支付|美团月付|使用美团支付)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.meituanPay)
        }
        if combined.range(of: #"(抖音支付|使用抖音支付|抖音还款)"#, options: .regularExpression) != nil {
            rules.allowedChannels.insert(.douyinPay)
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

    public static func resolveCard(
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
