import Foundation

/// Lightweight, read-only JSON snapshot written atomically by the main app into the shared App Group container
/// so WidgetKit and Share extensions render without linking GRDB, SQLite, WebKit, or AI frameworks under the
/// strict 30MB extension memory ceiling.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let defaultFilename = "widget-snapshot.json"

    public struct ActiveCampaignSummary: Identifiable, Codable, Equatable, Sendable {
        public var id: UUID
        public var issuerName: String
        public var title: String

        public init(id: UUID, issuerName: String, title: String) {
            self.id = id
            self.issuerName = issuerName
            self.title = title
        }
    }

    public struct MileageAccountSummary: Identifiable, Codable, Equatable, Sendable {
        public var id: UUID
        public var issuerName: String
        public var programName: String
        public var unitLabel: String
        public var balance: Double
        public var qualifyingSegments: Double
        public var nextExpiryDays: Int?
        public var nextExpiryDate: Date?
        public var nextExpiryMiles: Double?

        public init(
            id: UUID,
            issuerName: String,
            programName: String,
            unitLabel: String,
            balance: Double,
            qualifyingSegments: Double = 0,
            nextExpiryDays: Int? = nil,
            nextExpiryDate: Date? = nil,
            nextExpiryMiles: Double? = nil
        ) {
            self.id = id
            self.issuerName = issuerName
            self.programName = programName
            self.unitLabel = unitLabel
            self.balance = balance
            self.qualifyingSegments = qualifyingSegments
            self.nextExpiryDays = nextExpiryDays
            self.nextExpiryDate = nextExpiryDate
            self.nextExpiryMiles = nextExpiryMiles
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            issuerName = try c.decode(String.self, forKey: .issuerName)
            programName = try c.decode(String.self, forKey: .programName)
            unitLabel = try c.decode(String.self, forKey: .unitLabel)
            balance = try c.decode(Double.self, forKey: .balance)
            qualifyingSegments = try c.decodeIfPresent(Double.self, forKey: .qualifyingSegments) ?? 0
            nextExpiryDays = try c.decodeIfPresent(Int.self, forKey: .nextExpiryDays)
            nextExpiryDate = try c.decodeIfPresent(Date.self, forKey: .nextExpiryDate)
            nextExpiryMiles = try c.decodeIfPresent(Double.self, forKey: .nextExpiryMiles)
        }

        /// Dynamically computes days remaining relative to `now` using `nextExpiryDate` so WidgetKit
        /// countdowns advance across calendar days even without new DB writes.
        public func resolvedNextExpiryDays(now: Date = Date()) -> Int? {
            if let nextExpiryDate {
                var cal = Calendar(identifier: .iso8601)
                cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
                let startNow = cal.startOfDay(for: now)
                let startExp = cal.startOfDay(for: nextExpiryDate)
                return cal.dateComponents([.day], from: startNow, to: startExp).day
            }
            return nextExpiryDays
        }
    }

    public var generatedAt: Date
    public var pendingRewardsCount: Int
    public var expiringSoonCount: Int
    public var topRewardIssuer: String?
    public var topRewardTitle: String?
    public var topCampaignID: UUID?
    public var topCampaignIssuer: String?
    public var topCampaignTitle: String?
    public var topCampaignFraction: Double
    public var topCampaignProgressText: String?
    public var activeCampaignSummaries: [ActiveCampaignSummary]
    public var totalTrackedMiles: Double
    public var totalTrackedSegments: Double
    public var mileageExpiringWithin90Days: Double
    public var topMileageAccounts: [MileageAccountSummary]

    public init(
        generatedAt: Date = Date(),
        pendingRewardsCount: Int,
        expiringSoonCount: Int,
        topRewardIssuer: String? = nil,
        topRewardTitle: String? = nil,
        topCampaignID: UUID? = nil,
        topCampaignIssuer: String? = nil,
        topCampaignTitle: String? = nil,
        topCampaignFraction: Double = 0,
        topCampaignProgressText: String? = nil,
        activeCampaignSummaries: [ActiveCampaignSummary] = [],
        totalTrackedMiles: Double = 0,
        totalTrackedSegments: Double = 0,
        mileageExpiringWithin90Days: Double = 0,
        topMileageAccounts: [MileageAccountSummary] = []
    ) {
        self.generatedAt = generatedAt
        self.pendingRewardsCount = pendingRewardsCount
        self.expiringSoonCount = expiringSoonCount
        self.topRewardIssuer = topRewardIssuer
        self.topRewardTitle = topRewardTitle
        self.topCampaignID = topCampaignID
        self.topCampaignIssuer = topCampaignIssuer
        self.topCampaignTitle = topCampaignTitle
        self.topCampaignFraction = topCampaignFraction
        self.topCampaignProgressText = topCampaignProgressText
        self.activeCampaignSummaries = activeCampaignSummaries
        self.totalTrackedMiles = totalTrackedMiles
        self.totalTrackedSegments = totalTrackedSegments
        self.mileageExpiringWithin90Days = mileageExpiringWithin90Days
        self.topMileageAccounts = topMileageAccounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        pendingRewardsCount = try c.decode(Int.self, forKey: .pendingRewardsCount)
        expiringSoonCount = try c.decode(Int.self, forKey: .expiringSoonCount)
        topRewardIssuer = try c.decodeIfPresent(String.self, forKey: .topRewardIssuer)
        topRewardTitle = try c.decodeIfPresent(String.self, forKey: .topRewardTitle)
        topCampaignID = try c.decodeIfPresent(UUID.self, forKey: .topCampaignID)
        topCampaignIssuer = try c.decodeIfPresent(String.self, forKey: .topCampaignIssuer)
        topCampaignTitle = try c.decodeIfPresent(String.self, forKey: .topCampaignTitle)
        topCampaignFraction = try c.decodeIfPresent(Double.self, forKey: .topCampaignFraction) ?? 0
        topCampaignProgressText = try c.decodeIfPresent(String.self, forKey: .topCampaignProgressText)
        activeCampaignSummaries = try c.decodeIfPresent([ActiveCampaignSummary].self, forKey: .activeCampaignSummaries) ?? []
        totalTrackedMiles = try c.decodeIfPresent(Double.self, forKey: .totalTrackedMiles) ?? 0
        totalTrackedSegments = try c.decodeIfPresent(Double.self, forKey: .totalTrackedSegments) ?? 0
        mileageExpiringWithin90Days = try c.decodeIfPresent(Double.self, forKey: .mileageExpiringWithin90Days) ?? 0
        topMileageAccounts = try c.decodeIfPresent([MileageAccountSummary].self, forKey: .topMileageAccounts) ?? []
    }

    public static let empty = WidgetSnapshot(
        pendingRewardsCount: 0,
        expiringSoonCount: 0
    )
}

public enum WidgetSnapshotStore {
    /// Resolves the shared snapshot file URL inside an App Group container.
    public static func snapshotURL(appGroupIdentifier: String = DealRadarAppGroup.identifier) -> URL? {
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
