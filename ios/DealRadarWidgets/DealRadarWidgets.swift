import DealRadarCore
import SwiftUI
import WidgetKit

struct DealRadarWidgetEntry: TimelineEntry {
    let date: Date
    let pendingRewardsCount: Int
    let expiringSoonCount: Int
    let topRewardIssuer: String?
    let topRewardTitle: String?
    let topCampaignIssuer: String?
    let topCampaignTitle: String?
    let topCampaignFraction: Double
    let topCampaignProgressText: String?

    static let placeholder = DealRadarWidgetEntry(
        date: Date(),
        pendingRewardsCount: 3,
        expiringSoonCount: 1,
        topRewardIssuer: "招商银行",
        topRewardTitle: "周三美食满100减50券",
        topCampaignIssuer: "兴业银行",
        topCampaignTitle: "月月刷消费达标礼",
        topCampaignFraction: 0.62,
        topCampaignProgressText: "¥12,450 / ¥20,000"
    )
}

struct DealRadarWidgetProvider: TimelineProvider {
    private static let appGroupIdentifier = "group.com.dealradar.shared"

    func placeholder(in context: Context) -> DealRadarWidgetEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (DealRadarWidgetEntry) -> Void) {
        completion(loadLiveEntry() ?? .placeholder)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DealRadarWidgetEntry>) -> Void) {
        let entry = loadLiveEntry() ?? DealRadarWidgetEntry(
            date: Date(),
            pendingRewardsCount: 0,
            expiringSoonCount: 0,
            topRewardIssuer: nil,
            topRewardTitle: nil,
            topCampaignIssuer: nil,
            topCampaignTitle: nil,
            topCampaignFraction: 0,
            topCampaignProgressText: nil
        )
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadLiveEntry() -> DealRadarWidgetEntry? {
        guard let groupDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) else {
            return nil
        }
        let dbURL = groupDir.appendingPathComponent("dealradar.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let db = try? DatabaseService(databaseURL: dbURL),
              let deals = try? db.loadAllDeals() else {
            return nil
        }

        let now = Date()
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

        return DealRadarWidgetEntry(
            date: now,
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
}

struct DealRadarWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DealRadarWidgetEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: entry.expiringSoonCount > 0 ? "clock.badge.exclamationmark" : "gift")
                        .font(.caption2)
                    Text("\(entry.pendingRewardsCount)")
                        .font(.headline.bold())
                        .monospacedDigit()
                }
            }

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "tag.fill")
                        .font(.caption2)
                    Text("DealRadar · 待用 \(entry.pendingRewardsCount)")
                        .font(.caption2.weight(.semibold))
                }
                if let title = entry.topCampaignTitle, let progress = entry.topCampaignProgressText {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    ProgressView(value: entry.topCampaignFraction)
                    Text(progress)
                        .font(.caption2)
                        .monospacedDigit()
                } else if let title = entry.topRewardTitle {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                } else {
                    Text("暂无待处理优惠")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .systemSmall:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("待领奖励", systemImage: "gift.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if entry.expiringSoonCount > 0 {
                        Text("\(entry.expiringSoonCount) 临期")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(entry.pendingRewardsCount)")
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                Spacer()
                if let issuer = entry.topRewardIssuer, let title = entry.topRewardTitle {
                    Text(issuer)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                } else {
                    Text("所有优惠已清零")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .containerBackground(.fill.tertiary, for: .widget)

        default:
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("待用奖励", systemImage: "gift.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(entry.pendingRewardsCount)")
                            .font(.title.bold())
                            .monospacedDigit()
                        if entry.expiringSoonCount > 0 {
                            Text("\(entry.expiringSoonCount) 条即将过期")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if let title = entry.topRewardTitle {
                        Text(entry.topRewardIssuer ?? "")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(title)
                            .font(.caption.weight(.medium))
                            .lineLimit(2)
                    } else {
                        Text("暂无待领奖励")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Label("冲刺活动", systemImage: "flag.2.crossed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let title = entry.topCampaignTitle {
                        Text(entry.topCampaignIssuer ?? "")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(title)
                            .font(.caption.weight(.medium))
                            .lineLimit(2)
                        Spacer()
                        ProgressView(value: entry.topCampaignFraction)
                        if let progressText = entry.topCampaignProgressText {
                            Text(progressText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else {
                        Spacer()
                        Text("暂无进行中活动")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}

@main
struct DealRadarWidgetBundle: WidgetBundle {
    var body: some Widget {
        DealRadarSummaryWidget()
    }
}

struct DealRadarSummaryWidget: Widget {
    let kind = "DealRadarSummaryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DealRadarWidgetProvider()) { entry in
            DealRadarWidgetView(entry: entry)
        }
        .configurationDisplayName("DealRadar 优惠雷达")
        .description("随时查看待领奖励、临期提醒与进行中活动进度。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}
