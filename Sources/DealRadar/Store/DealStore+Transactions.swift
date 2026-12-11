import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Local Wallet & Transaction Auto-Progress

    public func reloadTransactionState() {
        userCards = (try? database.loadUserCards()) ?? []
        let allMatches = (try? database.loadTransactionMatches()) ?? []
        pendingTransactionMatches = allMatches.filter { $0.status == .pendingConfirm }
        let recentTxns = (try? database.loadRecentTransactionEvents(limit: 300)) ?? []
        recentTransactionsByID = Dictionary(uniqueKeysWithValues: recentTxns.map { ($0.id, $0) })
    }

    public func pendingMatches(for dealID: UUID) -> [(match: TransactionMatchRecord, transaction: TransactionEvent?)] {
        pendingTransactionMatches
            .filter { $0.dealID == dealID && $0.status == .pendingConfirm }
            .map { ($0, recentTransactionsByID[$0.transactionID]) }
    }

    public var totalPendingTransactionMatchesCount: Int {
        pendingTransactionMatches.count
    }

    /// Strictly local (<1ms) transaction SMS ingestion. Never sends transaction SMS to Cloud AI
    /// and never syncs raw transaction records to CloudKit — only confirmed aggregate campaign progress syncs.
    @discardableResult
    public func ingestTransactionFromMessage(_ message: IncomingMessage) -> Int {
        guard TransactionExtractorService.isCandidateTransactionMessage(sender: message.sender, text: message.text),
              let event = TransactionExtractorService.extract(
                sender: message.sender,
                text: message.text,
                receivedAt: message.date,
                sourceMessageID: message.sourceMessageID
              ) else {
            return 0
        }

        let inserted = (try? database.insertTransactionEventIfNew(event)) ?? false
        guard inserted else { return 0 }
        recentTransactionsByID[event.id] = event

        let existingMatches = (try? database.loadTransactionMatches()) ?? []
        let proposals = TransactionCampaignMatcher.match(
            transaction: event,
            against: deals,
            userCards: userCards,
            existingMatches: existingMatches,
            mode: .pendingConfirm
        )
        guard !proposals.isEmpty else { return 0 }

        var appliedCount = 0
        var pendingCount = 0

        for proposal in proposals {
            let record = TransactionMatchRecord(
                transactionID: event.id,
                dealID: proposal.dealID,
                periodKey: proposal.periodKey,
                deltaValue: proposal.deltaValue,
                unit: proposal.unit,
                status: proposal.recommendedStatus,
                matchedAt: event.transactionTime,
                reason: proposal.reason,
                transactionDedupHash: event.dedupHash
            )
            try? database.upsertTransactionMatch(record)

            if proposal.recommendedStatus == .applied,
               let idx = deals.firstIndex(where: { $0.id == proposal.dealID }) {
                TransactionCampaignMatcher.applyMatch(proposal, to: &deals[idx])
                deals[idx].userEdited = true
                try? database.upsertDeal(deals[idx])
                appliedCount += 1
            } else if proposal.recommendedStatus == .pendingConfirm {
                pendingTransactionMatches.insert(record, at: 0)
                pendingCount += 1
            }
        }

        try? database.saveLastTransactionRowID(message.rowID)

        if appliedCount > 0 {
            notifySyncDirtyIfEnabled()
            showToast("动账自动更新 \(appliedCount) 个活动进度")
        } else if pendingCount > 0 {
            showToast("检测到 \(pendingCount) 条待确认动账进度")
        }
        return proposals.count
    }

    /// Confirms a pending transaction match and applies its delta to the target campaign.
    public func confirmTransactionMatch(_ matchID: UUID) {
        guard let mIdx = pendingTransactionMatches.firstIndex(where: { $0.id == matchID }) else { return }
        var match = pendingTransactionMatches[mIdx]
        guard let dIdx = deals.firstIndex(where: { $0.id == match.dealID }) else { return }

        let txn = recentTransactionsByID[match.transactionID]
        var noteParts: [String] = []
        if let txn {
            noteParts.append(txn.issuerName)
            if let last4 = txn.cardLast4 { noteParts.append("*\(last4)") }
            if txn.channel != .unknown { noteParts.append(txn.channel.displayName) }
            if let merchant = txn.merchantName, !merchant.isEmpty { noteParts.append(merchant) }
        } else {
            noteParts.append(match.reason)
        }

        TransactionCampaignMatcher.applyDelta(
            deltaValue: match.deltaValue,
            unit: match.unit,
            timestamp: txn?.transactionTime ?? match.matchedAt,
            note: noteParts.joined(separator: " · "),
            sourceLabel: match.deltaValue < 0 ? "动账冲正确认" : "动账确认入账",
            transactionEventID: match.transactionID,
            to: &deals[dIdx]
        )
        deals[dIdx].userEdited = true
        try? database.upsertDeal(deals[dIdx])

        match.status = .applied
        try? database.upsertTransactionMatch(match)
        pendingTransactionMatches.remove(at: mIdx)
        notifySyncDirtyIfEnabled()
        showToast("已确认入账到「\(deals[dIdx].title)」")
    }

    /// Rejects a pending transaction match so it never prompts again for this campaign/period.
    public func rejectTransactionMatch(_ matchID: UUID) {
        guard let mIdx = pendingTransactionMatches.firstIndex(where: { $0.id == matchID }) else { return }
        var match = pendingTransactionMatches[mIdx]
        match.status = .rejected
        try? database.upsertTransactionMatch(match)
        pendingTransactionMatches.remove(at: mIdx)
        showToast("已忽略该条动账匹配")
    }

    /// Updates per-campaign transaction auto-matching rules (card last-4, channel, min amount, auto-apply toggle).
    public func updateCampaignAutoMatchRules(_ dealID: UUID, rules: CampaignAutoMatchRules) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var campaign = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        var sanitized = rules
        // Enforce safety invariant: merchant-restricted campaigns cannot enable silent auto-apply.
        if sanitized.requiresManualConfirm {
            sanitized.autoApply = false
        }
        campaign.autoMatchRules = sanitized
        deals[idx].campaign = campaign
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
        showToast("已更新动账匹配规则")
    }

    /// Adds or updates a card in the strictly local "My Wallet" profile.
    public func saveUserCard(_ card: UserCard) {
        let canonical = IssuerRegistry.canonicalName(for: card.issuerName)
        var normalized = card
        normalized.issuerName = canonical.isEmpty ? card.issuerName : canonical
        try? database.upsertUserCard(normalized)
        if let idx = userCards.firstIndex(where: { $0.id == normalized.id }) {
            userCards[idx] = normalized
        } else {
            userCards.append(normalized)
        }
        showToast("已保存卡片 \(normalized.issuerName) *\(normalized.cardLast4)")
    }

    public func deleteUserCard(_ id: UUID) {
        try? database.deleteUserCard(id: id)
        userCards.removeAll { $0.id == id }
        showToast("已移除卡片")
    }
}
