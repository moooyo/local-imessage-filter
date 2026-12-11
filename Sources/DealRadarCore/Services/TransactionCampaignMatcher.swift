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

            let rules = rulesByDealID[deal.id] ?? CampaignAutoMatchRules()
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

            // Determine recommended status according to AutoProgressMode and confidence / refund safeguards.
            let recommendedStatus: TransactionMatchStatus = {
                guard mode == .autoApply && transaction.confidence >= 0.90 else {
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
            sourceLabel: sourceLabel
        )

        campaign.progressHistory.insert(entry, at: 0)
        deal.campaign = campaign
        deal.updatedAt = Date()

        return entry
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
