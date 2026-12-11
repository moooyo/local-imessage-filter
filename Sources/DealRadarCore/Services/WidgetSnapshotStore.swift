import Foundation

/// Lightweight, read-only JSON snapshot written atomically by the main iOS app into the shared App Group container
/// so WidgetKit extensions render without opening a read-write SQLite connection or running migrations under the
/// strict 30MB WidgetKit memory ceiling.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let defaultFilename = "widget-snapshot.json"

    public var generatedAt: Date
    public var pendingRewardsCount: Int
    public var expiringSoonCount: Int
    public var topRewardIssuer: String?
    public var topRewardTitle: String?
    public var topCampaignIssuer: String?
    public var topCampaignTitle: String?
    public var topCampaignFraction: Double
    public var topCampaignProgressText: String?

    public init(
        generatedAt: Date = Date(),
        pendingRewardsCount: Int,
        expiringSoonCount: Int,
        topRewardIssuer: String? = nil,
        topRewardTitle: String? = nil,
        topCampaignIssuer: String? = nil,
        topCampaignTitle: String? = nil,
        topCampaignFraction: Double = 0,
        topCampaignProgressText: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.pendingRewardsCount = pendingRewardsCount
        self.expiringSoonCount = expiringSoonCount
        self.topRewardIssuer = topRewardIssuer
        self.topRewardTitle = topRewardTitle
        self.topCampaignIssuer = topCampaignIssuer
        self.topCampaignTitle = topCampaignTitle
        self.topCampaignFraction = topCampaignFraction
        self.topCampaignProgressText = topCampaignProgressText
    }

    public static let empty = WidgetSnapshot(
        pendingRewardsCount: 0,
        expiringSoonCount: 0
    )
}

public enum WidgetSnapshotStore {
    /// Builds a compact `WidgetSnapshot` from the current active deals array.
    public static func buildSnapshot(from deals: [DealItem], now: Date = Date()) -> WidgetSnapshot {
        let pendingRewards = deals
            .filter(\.isPendingReward)
            .sorted { lhs, rhs in
                switch (lhs.expireTime, rhs.expireTime) {
                case let (a?, b?): return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                }
            }
        let expiringSoon = deals.filter { $0.isExpiringWithin48Hours(now: now) }
        let activeCampaigns = deals
            .filter(\.isActiveCampaign)
            .sorted { ($0.campaign?.progressFraction ?? 0) > ($1.campaign?.progressFraction ?? 0) }

        let topReward = pendingRewards.first
        let topCampaign = activeCampaigns.first

        return WidgetSnapshot(
            generatedAt: now,
            pendingRewardsCount: pendingRewards.count,
            expiringSoonCount: expiringSoon.count,
            topRewardIssuer: topReward?.issuerName,
            topRewardTitle: topReward?.title,
            topCampaignIssuer: topCampaign?.issuerName,
            topCampaignTitle: topCampaign?.title,
            topCampaignFraction: topCampaign?.campaign?.progressFraction ?? 0,
            topCampaignProgressText: topCampaign?.campaign?.progressSummaryText
        )
    }

    /// Resolves the shared snapshot file URL inside an App Group container.
    public static func snapshotURL(appGroupIdentifier: String) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent(WidgetSnapshot.defaultFilename)
    }

    /// Atomically writes a snapshot to disk so concurrent WidgetKit readers never observe partial JSON.
    public static func write(_ snapshot: WidgetSnapshot, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    /// Reads the latest snapshot from disk (pure read-only file access, safe inside WidgetKit extensions).
    public static func read(from url: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }
}
