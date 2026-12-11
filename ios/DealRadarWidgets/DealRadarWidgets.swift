import DealRadarCore
import SwiftUI
import WidgetKit

struct DealRadarWidgetEntry: TimelineEntry {
    let date: Date
    let pendingRewardsCount: Int
    let expiringSoonCount: Int
    let topRewardIssuer: String?
    let topRewardTitle: String?
    let topCampaignID: UUID?
    let topCampaignIssuer: String?
    let topCampaignTitle: String?
    let topCampaignFraction: Double
    let topCampaignProgressText: String?

    var showsNumericProgress: Bool {
        guard let text = topCampaignProgressText, !text.isEmpty else { return false }
        return text.contains("/")
    }

    var rewardsURL: URL {
        URL(string: "dealradar://rewards")!
    }

    var campaignsURL: URL {
        if let id = topCampaignID {
            return URL(string: "dealradar://deal/\(id.uuidString)")!
        }
        return URL(string: "dealradar://campaigns")!
    }

    static let placeholder = DealRadarWidgetEntry(
        date: Date(),
        pendingRewardsCount: 3,
        expiringSoonCount: 1,
        topRewardIssuer: "招商银行",
        topRewardTitle: "周三美食满100减50券",
        topCampaignID: nil,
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
            topCampaignID: nil,
            topCampaignIssuer: nil,
            topCampaignTitle: nil,
            topCampaignFraction: 0,
            topCampaignProgressText: nil
        )
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadLiveEntry() -> DealRadarWidgetEntry? {
        guard let snapshotURL = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier),
              let snapshot = WidgetSnapshotStore.read(from: snapshotURL) else {
            return nil
        }

        let matchedCampaignID = snapshot.activeCampaignSummaries.first(where: {
            $0.title == snapshot.topCampaignTitle && $0.issuerName == snapshot.topCampaignIssuer
        })?.id ?? snapshot.activeCampaignSummaries.first?.id

        return DealRadarWidgetEntry(
            date: snapshot.generatedAt,
            pendingRewardsCount: snapshot.pendingRewardsCount,
            expiringSoonCount: snapshot.expiringSoonCount,
            topRewardIssuer: snapshot.topRewardIssuer,
            topRewardTitle: snapshot.topRewardTitle,
            topCampaignID: matchedCampaignID,
            topCampaignIssuer: snapshot.topCampaignIssuer,
            topCampaignTitle: snapshot.topCampaignTitle,
            topCampaignFraction: snapshot.topCampaignFraction,
            topCampaignProgressText: snapshot.topCampaignProgressText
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
            .containerBackground(.clear, for: .widget)
            .widgetURL(entry.rewardsURL)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "tag.fill")
                        .font(.caption2)
                    Text("DealRadar · 待用 \(entry.pendingRewardsCount)")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                if let title = entry.topCampaignTitle {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if entry.showsNumericProgress, let progress = entry.topCampaignProgressText {
                        HStack(spacing: 5) {
                            ProgressView(value: entry.topCampaignFraction)
                                .frame(maxWidth: 52)
                            Text(progress)
                                .font(.caption2)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    } else if let progress = entry.topCampaignProgressText, !progress.isEmpty {
                        Text(progress)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if let title = entry.topRewardTitle {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                } else {
                    Text("暂无待处理优惠")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(.clear, for: .widget)
            .widgetURL(entry.topCampaignTitle != nil ? entry.campaignsURL : entry.rewardsURL)

        case .systemSmall:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Label("待领奖励", systemImage: "gift.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    if entry.expiringSoonCount > 0 {
                        Text("\(entry.expiringSoonCount) 临期")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                Text("\(entry.pendingRewardsCount)")
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                Spacer()
                if let title = entry.topRewardTitle {
                    if let issuer = entry.topRewardIssuer, !issuer.isEmpty {
                        HStack(spacing: 4) {
                            IssuerBrandBadge(issuerName: issuer, size: 14)
                            Text(issuer)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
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
            .widgetURL(entry.rewardsURL)

        default:
            HStack(spacing: 14) {
                Link(destination: entry.rewardsURL) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("待用奖励", systemImage: "gift.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(entry.pendingRewardsCount)")
                                .font(.title.bold())
                                .monospacedDigit()
                            if entry.expiringSoonCount > 0 {
                                Text("\(entry.expiringSoonCount) 条即将过期")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                        Spacer()
                        if let title = entry.topRewardTitle {
                            if let issuer = entry.topRewardIssuer, !issuer.isEmpty {
                                HStack(spacing: 4) {
                                    IssuerBrandBadge(issuerName: issuer, size: 14)
                                    Text(issuer)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(title)
                                .font(.caption.weight(.medium))
                                .lineLimit(2)
                        } else {
                            Text("暂无待领奖励")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Divider()

                Link(destination: entry.campaignsURL) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("冲刺活动", systemImage: "flag.2.crossed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if let title = entry.topCampaignTitle {
                            if let issuer = entry.topCampaignIssuer, !issuer.isEmpty {
                                HStack(spacing: 4) {
                                    IssuerBrandBadge(issuerName: issuer, size: 14)
                                    Text(issuer)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(title)
                                .font(.caption.weight(.medium))
                                .lineLimit(2)
                            Spacer()
                            if entry.showsNumericProgress {
                                ProgressView(value: entry.topCampaignFraction)
                            }
                            if let progressText = entry.topCampaignProgressText, !progressText.isEmpty {
                                Text(progressText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        } else {
                            Spacer()
                            Text("暂无进行中活动")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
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
