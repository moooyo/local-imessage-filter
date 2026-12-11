import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Local Wallet & Transaction Auto-Progress

    public func reloadTransactionState() async {
        userCards = (try? await repository.loadUserCards()) ?? []
        let allMatches = (try? await repository.loadTransactionMatches()) ?? []
        pendingTransactionMatches = allMatches.filter { $0.status == .pendingConfirm }
        let recentTxns = (try? await repository.loadRecentTransactionEvents(limit: 300)) ?? []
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
    public func ingestTransactionFromMessage(_ message: IncomingMessage) async -> Int {
        guard TransactionExtractorService.isCandidateTransactionMessage(sender: message.sender, text: message.text),
              let event = TransactionExtractorService.extract(
                sender: message.sender,
                text: message.text,
                receivedAt: message.date,
                sourceMessageID: message.sourceMessageID
              ) else {
            return 0
        }

        let inserted = (try? await repository.insertTransactionEventIfNew(event)) ?? false
        guard inserted else { return 0 }
        recentTransactionsByID[event.id] = event

        let existingMatches = (try? await repository.loadTransactionMatches()) ?? []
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

            if proposal.recommendedStatus == .applied {
                var noteParts: [String] = []
                if event.direction.isNegative { noteParts.append(event.direction.displayName) }
                noteParts.append(event.issuerName)
                if let last4 = event.cardLast4 { noteParts.append("*\(last4)") }
                if event.channel != .unknown { noteParts.append(event.channel.displayName) }
                if let merchant = event.merchantName, !merchant.isEmpty { noteParts.append(merchant) }

                if let (persisted, _, _) = try? await repository.appendProgressDelta(
                    dealID: proposal.dealID,
                    signedDelta: proposal.deltaValue,
                    effectiveAt: event.transactionTime,
                    origin: proposal.deltaValue < 0 ? .transactionReversalDelta : .autoTransactionDelta,
                    transactionEventID: event.id,
                    note: noteParts.joined(separator: " · "),
                    sourceLabel: proposal.deltaValue < 0 ? "自动冲正" : "自动入账",
                    changeOrigin: .localTransaction
                ) {
                    replaceDealInMemory(persisted)
                    let eventID = persisted.campaign?.progressEvents.first?.id
                    try? await repository.upsertTransactionMatch(record, progressEventID: eventID)
                    appliedCount += 1
                }
            } else if proposal.recommendedStatus == .pendingConfirm {
                try? await repository.upsertTransactionMatch(record)
                pendingTransactionMatches.insert(record, at: 0)
                pendingCount += 1
            }
        }

        try? await repository.saveLastTransactionRowID(message.rowID)

        if appliedCount > 0 {
            showToast("动账自动更新 \(appliedCount) 个活动进度")
        } else if pendingCount > 0 {
            showToast("检测到 \(pendingCount) 条待确认动账进度")
        }
        return proposals.count
    }

    /// Confirms a pending transaction match and applies its delta to the target campaign via `DealRepository`.
    public func confirmTransactionMatch(_ matchID: UUID) {
        guard let mIdx = pendingTransactionMatches.firstIndex(where: { $0.id == matchID }) else { return }
        let dealTitle = deals.first(where: { $0.id == pendingTransactionMatches[mIdx].dealID })?.title ?? "活动"
        pendingTransactionMatches.remove(at: mIdx)
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.confirmTransactionMatch(matchID: matchID) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已确认入账到「\(dealTitle)」")
    }

    /// Rejects a pending transaction match so it never prompts again for this campaign/period.
    public func rejectTransactionMatch(_ matchID: UUID) {
        guard let mIdx = pendingTransactionMatches.firstIndex(where: { $0.id == matchID }) else { return }
        pendingTransactionMatches.remove(at: mIdx)
        Task { [repository] in
            try? await repository.rejectTransactionMatch(matchID: matchID)
        }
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
        let updated = deals[idx]
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.upsertLocalDeal(updated, origin: .localUser) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已更新动账匹配规则")
    }

    /// Adds or updates a card in the strictly local "My Wallet" profile.
    public func saveUserCard(_ card: UserCard) {
        let canonical = IssuerRegistry.canonicalName(for: card.issuerName)
        var normalized = card
        normalized.issuerName = canonical.isEmpty ? card.issuerName : canonical
        if let idx = userCards.firstIndex(where: { $0.id == normalized.id }) {
            userCards[idx] = normalized
        } else {
            userCards.append(normalized)
        }
        Task { [repository] in
            try? await repository.upsertUserCard(normalized)
        }
        showToast("已保存卡片 \(normalized.issuerName) *\(normalized.cardLast4)")
    }

    public func deleteUserCard(_ id: UUID) {
        userCards.removeAll { $0.id == id }
        Task { [repository] in
            try? await repository.deleteUserCard(id: id)
        }
        showToast("已移除卡片")
    }
}
