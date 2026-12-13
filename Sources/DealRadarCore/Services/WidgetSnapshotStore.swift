import Foundation

extension WidgetSnapshotStore {
    /// Builds a compact `WidgetSnapshot` from the current active deals and airline mileage accounts.
    public static func buildSnapshot(
        from deals: [DealItem],
        mileageAccounts: [MileageAccount] = [],
        sortOrder: DealSortOrder = .newest,
        now: Date = Date()
    ) -> WidgetSnapshot {
        let pendingRewards = deals
            .filter { $0.isPendingReward(now: now) }
            .sorted { lhs, rhs in
                switch sortOrder {
                case .newest:
                    return lhs.discoveredAt > rhs.discoveredAt
                case .expiringSoon:
                    switch (lhs.expireTime, rhs.expireTime) {
                    case let (a?, b?): return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                    }
                }
            }
        let expiringSoon = deals.filter { $0.isExpiringWithin48Hours(now: now) }
        let activeCampaigns = deals
            .filter { $0.isActiveCampaign(now: now) }
            .sorted { lhs, rhs in
                switch sortOrder {
                case .newest:
                    return lhs.discoveredAt > rhs.discoveredAt
                case .expiringSoon:
                    switch (lhs.expireTime, rhs.expireTime) {
                    case let (a?, b?): return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                    }
                }
            }

        let topReward = pendingRewards.first
        let topCampaign = activeCampaigns.first

        let summaries = activeCampaigns.prefix(20).map {
            WidgetSnapshot.ActiveCampaignSummary(id: $0.id, issuerName: $0.issuerName, title: $0.title)
        }

        let activeMileage = mileageAccounts.filter { !$0.isDeleted }
        let totalMiles = activeMileage.reduce(0) { $0 + $1.currentBalance }
        let totalSegments = activeMileage.reduce(0) { $0 + $1.qualifyingSegments }
        let expiring90 = activeMileage.reduce(0) { $0 + $1.expiringMiles(withinDays: 90, now: now) }
        let sortedMileage = activeMileage.sorted { lhs, rhs in
            let lDays = lhs.nextExpiryBatch(now: now)?.daysUntilExpiry(now: now) ?? Int.max
            let rDays = rhs.nextExpiryBatch(now: now)?.daysUntilExpiry(now: now) ?? Int.max
            if lDays != rDays { return lDays < rDays }
            return lhs.currentBalance > rhs.currentBalance
        }
        let mileageSummaries = sortedMileage.prefix(4).map { acc in
            let next = acc.nextExpiryBatch(now: now)
            return WidgetSnapshot.MileageAccountSummary(
                id: acc.id,
                issuerName: acc.issuerName,
                programName: acc.programName,
                unitLabel: acc.unitLabel,
                balance: acc.currentBalance,
                qualifyingSegments: acc.qualifyingSegments,
                nextExpiryDays: next?.daysUntilExpiry(now: now),
                nextExpiryDate: next?.expireDate,
                nextExpiryMiles: next?.milesAmount
            )
        }

        return WidgetSnapshot(
            generatedAt: now,
            pendingRewardsCount: pendingRewards.count,
            expiringSoonCount: expiringSoon.count,
            topRewardIssuer: topReward?.issuerName,
            topRewardTitle: topReward?.title,
            topCampaignID: topCampaign?.id,
            topCampaignIssuer: topCampaign?.issuerName,
            topCampaignTitle: topCampaign?.title,
            topCampaignFraction: topCampaign?.campaignProgressFraction ?? 0,
            topCampaignProgressText: topCampaign?.campaignProgressSummaryText,
            activeCampaignSummaries: Array(summaries),
            totalTrackedMiles: totalMiles,
            totalTrackedSegments: totalSegments,
            mileageExpiringWithin90Days: expiring90,
            topMileageAccounts: Array(mileageSummaries)
        )
    }
}
