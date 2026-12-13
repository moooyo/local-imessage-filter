import DealRadarExtensionKit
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

    var clampedCampaignFraction: Double {
        min(max(topCampaignFraction, 0), 1)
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
    private static let appGroupIdentifier = DealRadarAppGroup.identifier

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

        let matchedCampaignID = snapshot.topCampaignID
            ?? snapshot.activeCampaignSummaries.first(where: {
                $0.title == snapshot.topCampaignTitle && $0.issuerName == snapshot.topCampaignIssuer
            })?.id
            ?? snapshot.activeCampaignSummaries.first?.id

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
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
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
                        HStack(spacing: 4) {
                            ProgressView(value: entry.clampedCampaignFraction)
                                .widgetAccentable()
                                .frame(width: 36)
                            Text(progress)
                                .font(.caption2)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .layoutPriority(1)
                        }
                    } else if let progress = entry.topCampaignProgressText, !progress.isEmpty {
                        Text(progress)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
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
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                            .widgetAccentable()
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Text("\(entry.pendingRewardsCount)")
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                    .widgetAccentable()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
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
            .accessibilityElement(children: .combine)
            .containerBackground(.background, for: .widget)
            .widgetURL(entry.rewardsURL)

        default:
            HStack(spacing: 14) {
                Link(destination: entry.rewardsURL) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("待领奖励", systemImage: "gift.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(entry.pendingRewardsCount)")
                                .font(.title.bold())
                                .monospacedDigit()
                                .widgetAccentable()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .layoutPriority(1)
                            if entry.expiringSoonCount > 0 {
                                Text("\(entry.expiringSoonCount) 条即将过期")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                                    .widgetAccentable()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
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
                                ProgressView(value: entry.clampedCampaignFraction)
                                    .widgetAccentable()
                            }
                            if let progressText = entry.topCampaignProgressText, !progressText.isEmpty {
                                Text(progressText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .layoutPriority(1)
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
            .containerBackground(.background, for: .widget)
        }
    }
}

@main
struct DealRadarWidgetBundle: WidgetBundle {
    var body: some Widget {
        DealRadarSummaryWidget()
        DealRadarMileageWidget()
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

// MARK: - Airline Mileage Widget

struct DealRadarMileageEntry: TimelineEntry {
    let date: Date
    let totalTrackedMiles: Double
    let totalTrackedSegments: Double
    let expiringWithin90Days: Double
    let accounts: [WidgetSnapshot.MileageAccountSummary]

    var mileageURL: URL {
        URL(string: "dealradar://mileage")!
    }

    func accountURL(for id: UUID) -> URL {
        URL(string: "dealradar://mileage/\(id.uuidString)") ?? mileageURL
    }

    var nearestUrgentDays: Int? {
        accounts
            .compactMap(\.nextExpiryDays)
            .filter { $0 >= 0 && $0 <= 90 }
            .min()
    }

    static let placeholder = DealRadarMileageEntry(
        date: Date(),
        totalTrackedMiles: 86_500,
        totalTrackedSegments: 14.5,
        expiringWithin90Days: 3_200,
        accounts: [
            WidgetSnapshot.MileageAccountSummary(
                id: UUID(),
                issuerName: "中国国航",
                programName: "凤凰知音",
                unitLabel: "公里",
                balance: 38_200,
                qualifyingSegments: 8.5,
                nextExpiryDays: 45,
                nextExpiryMiles: 3_200
            ),
            WidgetSnapshot.MileageAccountSummary(
                id: UUID(),
                issuerName: "中国东方航空",
                programName: "东方万里行",
                unitLabel: "积分",
                balance: 24_800,
                qualifyingSegments: 4,
                nextExpiryDays: 260,
                nextExpiryMiles: 24_800
            ),
            WidgetSnapshot.MileageAccountSummary(
                id: UUID(),
                issuerName: "中国南方航空",
                programName: "明珠俱乐部",
                unitLabel: "公里",
                balance: 18_500,
                qualifyingSegments: 2,
                nextExpiryDays: nil,
                nextExpiryMiles: nil
            ),
            WidgetSnapshot.MileageAccountSummary(
                id: UUID(),
                issuerName: "吉祥航空",
                programName: "吉祥航空会员",
                unitLabel: "积分",
                balance: 5_000,
                qualifyingSegments: 0,
                nextExpiryDays: nil,
                nextExpiryMiles: nil
            )
        ]
    )
}

struct DealRadarMileageProvider: TimelineProvider {
    private static let appGroupIdentifier = DealRadarAppGroup.identifier

    func placeholder(in context: Context) -> DealRadarMileageEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (DealRadarMileageEntry) -> Void) {
        completion(loadLiveEntry() ?? .placeholder)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DealRadarMileageEntry>) -> Void) {
        let entry = loadLiveEntry() ?? DealRadarMileageEntry(
            date: Date(),
            totalTrackedMiles: 0,
            totalTrackedSegments: 0,
            expiringWithin90Days: 0,
            accounts: []
        )
        let nextRefresh = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date().addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadLiveEntry() -> DealRadarMileageEntry? {
        guard let snapshotURL = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier),
              let snapshot = WidgetSnapshotStore.read(from: snapshotURL) else {
            return nil
        }
        let now = Date()
        let refreshedAccounts = snapshot.topMileageAccounts.map { acc -> WidgetSnapshot.MileageAccountSummary in
            var copy = acc
            copy.nextExpiryDays = acc.resolvedNextExpiryDays(now: now)
            return copy
        }
        // Recompute expiring miles across midnight strictly for non-expired batches (0 <= days <= 90)
        // so already-expired negative-day batches never remain stuck in the 90-day expiring counter.
        let recomputedExpiring = refreshedAccounts.reduce(0.0) { sum, acc in
            guard let days = acc.nextExpiryDays, days >= 0, days <= 90, let miles = acc.nextExpiryMiles else {
                return sum
            }
            return sum + miles
        }
        let hasExpiredBatchInTop = refreshedAccounts.contains { ($0.nextExpiryDays ?? 0) < 0 }
        let effectiveExpiring = hasExpiredBatchInTop
            ? recomputedExpiring
            : max(snapshot.mileageExpiringWithin90Days, recomputedExpiring)
        return DealRadarMileageEntry(
            date: now,
            totalTrackedMiles: snapshot.totalTrackedMiles,
            totalTrackedSegments: snapshot.totalTrackedSegments,
            expiringWithin90Days: effectiveExpiring,
            accounts: refreshedAccounts
        )
    }
}

struct DealRadarMileageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: DealRadarMileageEntry

    private func formatNumber(_ val: Double) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: val.rounded()), number: .decimal)
    }

    private func formatSegments(_ val: Double) -> String {
        let rounded = (val * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.05 {
            return "\(Int(rounded.rounded())) 航段"
        }
        return String(format: "%.1f 航段", rounded)
    }

    private func expiryLabel(days: Int) -> String {
        days < 0 ? "已到期" : (days == 0 ? "今日到期" : "\(days)天后过期")
    }

    private func compactExpiryLabel(days: Int) -> String {
        days < 0 ? "到期" : (days == 0 ? "今日" : "\(days)天")
    }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "airplane.circle.fill")
                    Text("航司里程")
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(formatNumber(entry.totalTrackedMiles))
                        .monospacedDigit()
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                }
                .font(.caption2.weight(.semibold))

                if let urgent = entry.accounts.first(where: { ($0.nextExpiryDays ?? Int.max) <= 90 }),
                   let days = urgent.nextExpiryDays,
                   let miles = urgent.nextExpiryMiles {
                    Text("\(urgent.issuerName) \(expiryLabel(days: days))")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("\(formatNumber(miles)) \(urgent.unitLabel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                } else if let top = entry.accounts.first {
                    Text(top.issuerName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("\(formatNumber(top.balance)) \(top.unitLabel)")
                            .monospacedDigit()
                        if top.qualifyingSegments > 0 {
                            Text("· \(formatSegments(top.qualifyingSegments))")
                                .monospacedDigit()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                } else {
                    Text("点击添加常旅客账户")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .containerBackground(.clear, for: .widget)
            .widgetURL(entry.mileageURL)

        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Label("航司里程", systemImage: "airplane.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    if let days = entry.nearestUrgentDays {
                        Text(compactExpiryLabel(days: days))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(days <= 30 ? .red : .orange)
                            .widgetAccentable()
                            .fixedSize(horizontal: true, vertical: false)
                    } else if entry.expiringWithin90Days > 0 {
                        Text("临期")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .widgetAccentable()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(formatNumber(entry.totalTrackedMiles))
                        .font(.title2.bold())
                        .monospacedDigit()
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                    if entry.totalTrackedSegments > 0 {
                        Text(formatSegments(entry.totalTrackedSegments))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }

                Spacer(minLength: 2)

                if entry.accounts.isEmpty {
                    Text("添加常用航司追踪里程、航段与过期")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    ForEach(entry.accounts.prefix(2)) { acc in
                        HStack(spacing: 4) {
                            IssuerBrandBadge(issuerName: acc.issuerName, domain: .airline, size: 14)
                            Text(acc.issuerName)
                                .font(.caption2)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(formatNumber(acc.balance))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .layoutPriority(1)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .containerBackground(.background, for: .widget)
            .widgetURL(entry.mileageURL)

        default:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label("航司里程账本", systemImage: "airplane.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if entry.expiringWithin90Days > 0 {
                        Text("临期 \(formatNumber(entry.expiringWithin90Days))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(renderingMode == .fullColor ? .orange : .primary)
                            .monospacedDigit()
                            .widgetAccentable()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background {
                                if renderingMode == .fullColor {
                                    Capsule().fill(Color.orange.opacity(0.14))
                                } else {
                                    Capsule().strokeBorder(.primary.opacity(0.35), lineWidth: 0.75)
                                }
                            }
                    }
                    if entry.totalTrackedSegments > 0 {
                        Text(formatSegments(entry.totalTrackedSegments))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Text("总计 \(formatNumber(entry.totalTrackedMiles))")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                }

                if entry.accounts.isEmpty {
                    Spacer()
                    Text("尚未追踪航司里程，点击添加国航 / 东航 / 南航 / 吉祥 / 海航等账户")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                        ForEach(entry.accounts.prefix(4)) { acc in
                            Link(destination: entry.accountURL(for: acc.id)) {
                                HStack(spacing: 6) {
                                    IssuerBrandBadge(issuerName: acc.issuerName, domain: .airline, size: 20)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 3) {
                                            Text(acc.issuerName)
                                                .font(.caption2.weight(.semibold))
                                                .lineLimit(1)
                                            Spacer(minLength: 2)
                                            if let days = acc.nextExpiryDays, days <= 90 {
                                                Text(compactExpiryLabel(days: days))
                                                    .font(.caption2.weight(.semibold))
                                                    .monospacedDigit()
                                                    .foregroundStyle(days <= 30 ? .red : .orange)
                                                    .widgetAccentable()
                                                    .lineLimit(1)
                                                    .fixedSize(horizontal: true, vertical: false)
                                            }
                                        }
                                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                                            Text(formatNumber(acc.balance))
                                                .font(.caption.weight(.bold))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.75)
                                                .layoutPriority(1)
                                            Text(acc.unitLabel)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.75)
                                            if acc.qualifyingSegments > 0 {
                                                Text("· \(formatSegments(acc.qualifyingSegments))")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                                    .lineLimit(1)
                                                    .minimumScaleFactor(0.7)
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .containerBackground(.background, for: .widget)
            .widgetURL(entry.mileageURL)
        }
    }
}

struct DealRadarMileageWidget: Widget {
    let kind = "DealRadarMileageWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DealRadarMileageProvider()) { entry in
            DealRadarMileageWidgetView(entry: entry)
        }
        .configurationDisplayName("航司里程追踪")
        .description("展示常用航司可用里程、定级航段与临期倒计时。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
