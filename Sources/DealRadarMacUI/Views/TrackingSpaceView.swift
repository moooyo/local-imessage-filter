import DealRadarCore
import SwiftUI

/// Title-led Tracking list row matching `Tracking.dc.html`.
public struct TrackedCampaignRowView: View {
    let row: TrackedCampaignRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenReminder: (() -> Void)?
    let onOpenProgress: (() -> Void)?
    let onOpenPriorPeriod: (() -> Void)?

    public init(
        row: TrackedCampaignRow,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenReminder: (() -> Void)? = nil,
        onOpenProgress: (() -> Void)? = nil,
        onOpenPriorPeriod: (() -> Void)? = nil
    ) {
        self.row = row
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenReminder = onOpenReminder
        self.onOpenProgress = onOpenProgress
        self.onOpenPriorPeriod = onOpenPriorPeriod
    }

    public var body: some View {
        let awards = store?.linkedEntitlements(offerId: row.id, periodKey: row.currentParticipation.periodKey) ?? []
        let badge = rowStatusBadge(awards: awards)
        let ratio = progressBarFraction

        HStack(alignment: .top, spacing: 11) {
            IssuerMarkView(issuer: row.offer.issuer, size: 34, cornerRadius: 9)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Text(row.offer.title)
                        .font(DRFont.rowTitle)
                        .foregroundStyle(row.isStopped ? DRColor.dim : DRColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    SemanticTag(badge.title, tone: badge.tone)
                        .layoutPriority(2)
                }

                Text(rowSubtitleLine(awards: awards))
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
                    .monospacedDigit()

                if let ratio {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DRColor.hover)
                                .frame(height: 4)
                            if ratio > 0 {
                                Capsule()
                                    .fill(DRColor.solid)
                                    .frame(width: max(4, geo.size.width * ratio), height: 4)
                            }
                        }
                    }
                    .frame(height: 4)
                    .padding(.vertical, 1)
                }

                HStack(alignment: .center, spacing: 6) {
                    let milestone = rowMilestoneLine(awards: awards)
                    Text(milestone.text)
                        .accessibilityIdentifier("tracking.row.status")
                        .font(DRFont.footnote.weight(milestone.isUrgent ? .semibold : .regular))
                        .foregroundStyle(milestone.isUrgent ? DRColor.gold : DRColor.dim)
                        .lineLimit(1)
                        .monospacedDigit()

                    Spacer(minLength: 4)

                    if let prior = row.priorPeriodNote {
                        priorPeriodPill(prior)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .modifier(DRRowHoverBackground(
            isSelected: isSelected,
            selectedFill: DRColor.tint,
            hoverFill: DRColor.hover,
            cornerRadius: 12,
            highContrastBorderColor: DRColor.accent.opacity(0.6)
        ))
        .onTapGesture {
            onSelect?()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tracking.row.\(row.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            if let store {
                if let occ = row.openOccurrence, occ.canConfirmNow {
                    if fitStatus == .eligible {
                        Button {
                            writeOccurrence(store) { _ = try store.confirmOpenOccurrence(identity: occ.identity) }
                        } label: {
                            Label("记录本期报名", systemImage: "checkmark.circle")
                        }
                    } else if fitStatus == .pending {
                        Button {
                            store.openOffer(id: row.id, fromTitle: "跟踪")
                        } label: {
                            Label("核对资格", systemImage: "questionmark.circle")
                        }
                    }
                    Button {
                        writeOccurrence(store) { try store.skipOccurrence(identity: occ.identity) }
                    } label: {
                        Label("跳过本场", systemImage: "forward")
                    }
                }
                if let onOpenProgress, row.canRecordProgress {
                    Button {
                        onOpenProgress()
                    } label: {
                        Label("记录当期进度…", systemImage: "chart.bar.doc.horizontal")
                    }
                }
                if row.canSetMonthlySpendReset {
                    let monthly = row.offer.planningRules?.resetsSpendMonthly == true
                    Button {
                        writeOccurrence(store) { try store.setMonthlySpendReset(!monthly, for: row) }
                    } label: {
                        Label(monthly ? "关闭每月重算消费" : "有效期内每月重算消费", systemImage: monthly ? "checkmark.circle" : "calendar.badge.clock")
                    }
                }
                if let onOpenReminder, !row.isStopped && !row.phases.contains(.history) {
                    Button {
                        onOpenReminder()
                    } label: {
                        Label("提醒设置…", systemImage: "bell.badge")
                    }
                }
                Divider()
                Button {
                    store.openOffer(id: row.offer.id, fromTitle: "跟踪")
                } label: {
                    Label("查看原活动", systemImage: "safari")
                }
                Button(role: row.isStopped ? nil : .destructive) {
                    _ = store.toggleTracking(offerId: row.offer.id)
                } label: {
                    Label(row.isStopped ? "恢复跟踪" : "停止跟踪", systemImage: row.isStopped ? "arrow.clockwise" : "xmark.circle")
                }
            }
        }
    }

    private func rowStatusBadge(awards: [EntitlementRecord]) -> (title: String, tone: SemanticTag.Tone) {
        if row.isStopped { return ("已停止", .neutral) }
        if let occ = row.openOccurrence, occ.canConfirmNow {
            if fitStatus == .ineligible { return ("不适用", .neutral) }
            return ("待报名", .warning)
        }
        if awards.contains(where: { $0.state == .claimable }) {
            return ("待领取", .warning)
        }
        if awards.contains(where: { $0.state == .promised }) || row.phases.contains(.promised) {
            return ("待发放", .warning)
        }
        if row.isSpendAchieved { return ("已达标", .positive) }
        if row.phases.contains(.claimable) { return ("待领取", .warning) }
        if row.phases.contains(.history) { return ("本期已结束", .neutral) }
        return ("进行中", .accent)
    }

    private func rowSubtitleLine(awards: [EntitlementRecord]) -> String {
        let issuer = IssuerRegistry.canonicalName(for: row.offer.issuer)
        if let progress = row.headlineProgress {
            let cutoff = progress.cutoffDate.map { " · 截至 \($0.month)月\($0.day)日" } ?? ""
            if let value = progress.value,
               let tiers = row.offer.planningRules?.tiers {
                let matching = tiers
                    .filter { $0.threshold.unit == value.unit }
                    .sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
                if let targetTier = matching.first(where: { value.minorUnits < $0.threshold.minorUnits }) ?? matching.last {
                    let ratioText = "\(formattedGroupedQuantity(value)) / \(formattedGroupedQuantity(targetTier.threshold))"
                    return "\(issuer) · \(ratioText)\(cutoff)"
                }
            }
            let cleaned = progress.label
                .replacingOccurrences(of: "手动记录 · ", with: "")
                .replacingOccurrences(of: "官方进度 · ", with: "")
            let compactCutoff = progress.cutoffDate.map { d in
                cleaned.count > 12 ? " · \(d.month)/\(d.day)" : " · 截至 \(d.month)月\(d.day)日"
            } ?? ""
            return "\(issuer) · \(cleaned)\(compactCutoff)"
        }
        if let pendingAward = awards.first(where: { $0.state == .promised || $0.state == .claimable }) {
            let val = pendingAward.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty {
                return "\(issuer) · \(val)"
            }
        }
        let remText: String = switch row.currentParticipation.reminderLevel {
        case .off: "提醒关"
        case .normal: "提醒开"
        case .mustGrab: "必抢提醒"
        }
        return "\(issuer) · \(remText)"
    }

    private var progressBarFraction: Double? {
        guard !row.isStopped, let progress = row.headlineProgress else { return nil }
        if progress.isAchieved { return 1.0 }
        // 1. Unit-matched spend/count tiers take priority
        if let value = progress.value,
           let tiers = row.offer.planningRules?.tiers {
            let matching = tiers
                .filter { $0.threshold.unit == value.unit }
                .sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
            if let targetTier = matching.first(where: { value.minorUnits < $0.threshold.minorUnits }) ?? matching.last,
               targetTier.threshold.minorUnits > 0 {
                return min(1.0, max(0.0, Double(value.minorUnits) / Double(targetTier.threshold.minorUnits)))
            }
        }
        // 2. Explicit `X / Y` progress ratio in label (e.g. "已完成 2 / 5 笔", "¥2,000 / ¥5,000")
        let ns = progress.label as NSString
        if let match = Self.progressRatioRegex.firstMatch(in: progress.label, range: NSRange(location: 0, length: ns.length)),
           let num = Double(ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")),
           let den = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")),
           den > 0 {
            return min(1.0, max(0.0, num / den))
        }
        // 3. Count fallback to period quota only when no explicit X / Y ratio is present
        if let value = progress.value,
           value.unit == .count,
           let quota = row.offer.planningRules?.periodQuota,
           quota.count > 0 {
            let currentCount = NSDecimalNumber(decimal: value.decimalValue).doubleValue
            return min(1.0, max(0.0, currentCount / Double(quota.count)))
        }
        return nil
    }

    private static let progressRatioRegex = try! NSRegularExpression(
        pattern: #"(\d[\d,]*(?:\.\d+)?)\s*(?:次|笔|单|天|元|点|里程)?\s*/\s*(?:¥|\$|HK\$)?\s*(\d[\d,]*(?:\.\d+)?)"#
    )

    private func rowMilestoneLine(awards: [EntitlementRecord]) -> (text: String, isUrgent: Bool) {
        if row.isStopped { return ("已停止后续跟踪", false) }
        if row.isHistoryOnly { return ("本期已结束", false) }
        if let occ = row.openOccurrence, occ.canConfirmNow {
            let formatted = formatTrackingDateWithOptionalTime(occ.deadlineLabel, slotKey: occ.slotKey, offer: row.offer)
            let label = formatted.isEmpty ? "待确认报名" : "\(formatted) 报名截止"
            return (label, true)
        }
        if awards.contains(where: { $0.state == .claimable }) {
            return ("奖励已达标 · 待领取", true)
        }
        if let promisedAward = awards.first(where: { $0.state == .promised }) {
            let rawPayout = promisedAward.expectedPayoutDeadline ?? promisedAward.rewardMetadata.estimatedPayoutDate
            if let rawPayout, let parsed = CalendarPlanner.parseDeadline(rawPayout) {
                let zone = CalendarPlanner.governingTimeZone(for: row.offer)
                let civil: CivilDate = switch parsed {
                case .dateOnly(let d): d
                case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: zone)
                }
                return ("预计 \(civil.month)月\(civil.day)日前发放 · 仅供参考", false)
            }
            return ("预计发放中 · 仅供参考", false)
        }
        if let precomputedDrop = row.nextDropSummary {
            return (precomputedDrop, false)
        }
        if row.fitStatus == nil, let store, row.offer.planningRules?.dropSchedule != nil {
            let slots = store.trackingSlots(for: row, periodKey: row.currentParticipation.periodKey, focus: nil)
            if let nextDrop = slots.first(where: { $0.id.kind == .timedDrop && ($0.state == .upcoming || $0.state == .pending) }) {
                let d = nextDrop.occurrence.localDate
                if let exact = nextDrop.occurrence.exactTime {
                    let hhmm = formatCalendarHHmm(exact, timeZoneID: nextDrop.occurrence.governingTimeZoneID)
                    return ("下一场 \(d.month)月\(d.day)日 \(hhmm)", false)
                }
                return ("下一场 \(d.month)月\(d.day)日", false)
            }
        }
        if let deadline = row.offer.deadline, !deadline.isEmpty {
            let formatted = formatTrackingDateWithOptionalTime(deadline, offer: row.offer)
            let suffix = row.offer.category == .taskCampaign ? "达标截止" : "截止"
            return ("\(formatted) \(suffix)", false)
        }
        return (row.listStatus(fitStatus: fitStatus, currentAwards: awards), false)
    }

    @ViewBuilder
    private func priorPeriodPill(_ prior: PriorPeriodInlineNote) -> some View {
        let shortText: String = {
            let monthPrefix = prior.periodKey.split(separator: "-").last.flatMap { Int($0) }.map { "\($0)月" }
            let shortStatus = prior.statusText.components(separatedBy: " · ").first ?? prior.statusText
            let valuePart = prior.valueDisplay?.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = [monthPrefix, valuePart, shortStatus]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return parts.joined(separator: " ")
        }()
        let pill = Text(shortText)
            .font(DRFont.captionStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                isSelected ? DRColor.accent.opacity(0.20) : DRColor.tint,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .lineLimit(1)

        if let onOpenPriorPeriod {
            Button(action: onOpenPriorPeriod) { pill }
                .buttonStyle(.plain)
                .fixedSize()
                .help("\(prior.label) · \(prior.statusText)")
                .accessibilityLabel("查看上期未结奖励")
                .accessibilityIdentifier("tracking.prior-period")
        } else {
            pill
        }
    }

    private var fitStatus: FitStatus? {
        row.fitStatus ?? store?.offerDetail(offerId: row.id)?.fitStatus
    }

    private func writeOccurrence(_ store: WorkspaceStore, perform: () throws -> Void) {
        do {
            try perform()
            store.scheduleNotificationReconcile()
        } catch {
            store.showToast(error.localizedDescription)
        }
    }
}

extension TrackedCampaignRow {
    /// A single current-period state. Other periods remain accessible through their own link.
    func listStatus(fitStatus: FitStatus?, currentAwards: [EntitlementRecord]) -> String {
        if isStopped { return "已停止" }
        if let occurrence = openOccurrence, occurrence.canConfirmNow {
            if fitStatus == .ineligible { return "不适用" }
            return occurrence.deadlineLabel.isEmpty ? "未报名" : "未报名 · \(occurrence.deadlineLabel)"
        }
        if currentAwards.contains(where: { $0.state == .claimable }) { return "待领取" }
        if currentAwards.contains(where: { $0.state == .promised }) { return "待发放" }
        if isSpendAchieved { return "已达标" }
        if canRecordProgress {
            guard let progress = headlineProgress else { return "待完成" }
            let prefix = progress.origin == .official ? "官方进度 · " : "手动记录 · "
            let label = progress.label.hasPrefix(prefix) ? String(progress.label.dropFirst(prefix.count)) : progress.label
            return "待完成 · \(label)"
        }
        return statusText
    }
}

private extension TrackedCampaignRow {
    var canRecordProgress: Bool {
        !isStopped && !phases.contains(.history) && offer.category == .taskCampaign && !phases.contains(.claimable)
    }

    @MainActor
    func claimableAward(in store: WorkspaceStore) -> EntitlementRecord? {
        store.linkedEntitlements(offerId: id, periodKey: currentParticipation.periodKey)
            .first { $0.state == .claimable }
    }
}

/// Multi-select phase filter pills with counts matching `Tracking.dc.html`.
public struct TrackingHeaderControlsView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let counts = store.trackingPhaseCounts()

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(TrackingPhaseFilter.allCases) { phase in
                    let isOn = store.selectedTrackingPhases.contains(phase)
                    let count = counts[phase] ?? 0
                    phaseFilterPill(phase: phase, count: count, isOn: isOn)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func phaseFilterPill(phase: TrackingPhaseFilter, count: Int, isOn: Bool) -> some View {
        Button {
            if isOn {
                store.selectedTrackingPhases.remove(phase)
            } else {
                store.selectedTrackingPhases.insert(phase)
            }
        } label: {
            HStack(spacing: 4) {
                Text(phase.title)
                    .font(DRFont.captionStrong)
                    .foregroundStyle(isOn ? Color.white : DRColor.ink)
                Text("\(count)")
                    .font(DRFont.caption)
                    .foregroundStyle(isOn ? Color.white.opacity(0.85) : DRColor.dim)
                    .monospacedDigit()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(isOn ? DRColor.solid : DRColor.hover, in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Interactive multi-month Tracking Calendar matching `TrackingCalendar.dc.html` & `TrackingDark.dc.html`.
public struct TrackingCalendarView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private let weekdayHeaders = ["一", "二", "三", "四", "五", "六", "日"]
    private let showsCompactCells: Bool
    private let showsEmbeddedMonthControls: Bool

    public init(store: WorkspaceStore, showsCompactCells: Bool = false, showsEmbeddedMonthControls: Bool = false) {
        self.store = store
        self.showsCompactCells = showsCompactCells
        self.showsEmbeddedMonthControls = showsEmbeddedMonthControls
    }

    private struct CalendarCellDate: Identifiable {
        let date: CivilDate
        let isCurrentMonth: Bool
        var id: String { "\(date.isoString)-\(isCurrentMonth)" }
    }

    public var body: some View {
        let events = store.calendarEvents()
        let eventsByDay = Dictionary(grouping: events, by: \.localDate)
        let monthDays = buildMonthCells(year: store.calendarYear, month: store.calendarMonth)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Text("\(String(store.calendarYear)) 年 \(store.calendarMonth) 月")
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()

                Spacer()

                if showsEmbeddedMonthControls {
                    HStack(spacing: 0) {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: -1)
                                focusSelectedDay()
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DRColor.ink)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("上个月")
                        .help("上个月")

                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.jumpCalendarToToday()
                                focusSelectedDay()
                            }
                        } label: {
                            Text("今天")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: 1)
                                focusSelectedDay()
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DRColor.ink)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("下个月")
                        .help("下个月")
                    }
                    .padding(.horizontal, 3)
                    .background(DRColor.hover, in: Capsule())
                    .fixedSize()
                }
            }

            // 4-item Legend row matching TrackingCalendar.dc.html
            HStack(spacing: 14) {
                legendItem("截止", fill: DRColor.gold, isOutlined: false)
                legendItem("开抢 / 场次", fill: DRColor.accent, isOutlined: false)
                legendItem("个人提醒", fill: DRColor.plum, isOutlined: false)
                legendItem("预计发放", fill: DRColor.dim, isOutlined: true)
            }

            if !store.selectedTrackingPhases.isEmpty {
                let names = TrackingPhaseFilter.allCases.filter { store.selectedTrackingPhases.contains($0) }
                    .map(\.title).joined(separator: "、")
                HStack {
                    Text("已按「\(names)」筛选 · 本月 \(events.count) 项")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.accent)
                    Spacer()
                    Button("显示全部") {
                        store.selectedTrackingPhases.removeAll()
                    }
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Centered single-character weekday header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            // Calendar Grid filling available vertical height cleanly (scrolls gracefully on 6-week months in short windows)
            GeometryReader { geo in
                let rowCount = max(1, monthDays.count / 7)
                let spacing: CGFloat = 6
                let naturalHeight = floor((geo.size.height - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount))
                let cellHeight = max(84, naturalHeight)
                let grid = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: 7), spacing: spacing) {
                    ForEach(monthDays) { cell in
                        let date = cell.date
                        let dayEvents = cell.isCurrentMonth ? (eventsByDay[date] ?? []) : []
                        let isSelected = cell.isCurrentMonth && date == store.selectedCalendarDay
                        let isToday = date == store.referenceDate
                        let isPast = date < store.referenceDate
                        let cellBackground: Color = {
                            if !cell.isCurrentMonth { return .clear }
                            if isSelected {
                                return colorScheme == .dark ? DRColor.tint : DRColor.accent.opacity(0.08)
                            }
                            return DRColor.page
                        }()

                        let cellContent = VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                if isToday {
                                    Text("\(date.day)")
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(Color.white)
                                        .monospacedDigit()
                                        .frame(width: 22, height: 22)
                                        .background(DRColor.solid, in: Circle())
                                } else {
                                    Text("\(date.day)")
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(
                                            !cell.isCurrentMonth
                                                ? DRColor.dim.opacity(colorScheme == .dark ? 0.85 : 0.75)
                                                : (isPast ? DRColor.dim : DRColor.ink)
                                        )
                                        .monospacedDigit()
                                        .padding(.leading, 2)
                                        .frame(minHeight: 22, alignment: .leading)
                                }
                                Spacer(minLength: 0)
                            }

                            if !showsCompactCells {
                                ForEach(dayEvents.prefix(2), id: \.identity.stableID) { ev in
                                    calendarEventPill(ev, isPast: isPast)
                                }
                                if dayEvents.count > 2 {
                                    Text("+\(dayEvents.count - 2)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(DRColor.dim)
                                        .padding(.leading, 2)
                                }
                            } else if let first = dayEvents.first {
                                HStack(spacing: 2) {
                                    Circle()
                                        .fill(eventColor(first, isPast: isPast).fg)
                                        .frame(width: 5, height: 5)
                                    Text("\(dayEvents.count)")
                                        .font(DRFont.captionStrong)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                }
                            }

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, minHeight: cellHeight, maxHeight: cellHeight, alignment: .topLeading)
                        .background(
                            cellBackground,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(DRColor.accent, lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                        }

                        if cell.isCurrentMonth {
                            Button {
                                store.selectedCalendarDay = date
                                if let first = dayEvents.first {
                                    focusCalendarEvent(first)
                                }
                            } label: {
                                cellContent
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(date.month) 月 \(date.day) 日\(isToday ? " · 今天" : "")")
                            .accessibilityValue(dayEvents.map { shortCalendarLabel(for: $0) }.joined(separator: "、"))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        } else {
                            cellContent
                                .accessibilityHidden(true)
                        }
                    }
                }
                ScrollView(.vertical, showsIndicators: naturalHeight < 84) {
                    grid
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private func legendItem(_ label: String, fill: Color, isOutlined: Bool) -> some View {
        HStack(spacing: 5) {
            if isOutlined {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(fill, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
            } else {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(fill)
                    .frame(width: 8, height: 8)
            }
            Text(label)
                .font(DRFont.caption)
                .foregroundStyle(DRColor.dim)
        }
    }

    private func calendarEventPill(_ ev: CalendarEvent, isPast: Bool) -> some View {
        let style = eventColor(ev, isPast: isPast)
        return Text(shortCalendarLabel(for: ev))
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(style.fg)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .allowsTightening(true)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                if style.isOutlined {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 1)
                }
            }
    }

    private func eventColor(_ ev: CalendarEvent, isPast: Bool) -> (fg: Color, bg: Color, isOutlined: Bool) {
        if ev.isInformational {
            return (DRColor.dim, DRColor.hover, false)
        }
        if isPast {
            return (DRColor.dim, DRColor.hover, false)
        }
        switch ev.identity {
        case .trackedOccurrence(let occ):
            switch occ.kind {
            case .personalReminder:
                return (DRColor.plum, DRColor.lav, false)
            case .timedDrop:
                return (DRColor.accent, DRColor.tint, false)
            case .enrollmentWindow, .campaignDeadline:
                return (DRColor.gold, DRColor.sand, false)
            }
        case .overduePayoutCheck, .walletExpiry, .rollingBatchExpiry, .airlineValidity, .cardAnnualFee, .cardRepayment:
            return (DRColor.gold, DRColor.sand, false)
        default:
            return (DRColor.accent, DRColor.tint, false)
        }
    }

    private func focusSelectedDay() {
        if let event = store.calendarEvents().first(where: { $0.localDate == store.selectedCalendarDay }) {
            focusCalendarEvent(event)
        }
    }

    private func focusCalendarEvent(_ event: CalendarEvent) {
        switch event.identity {
        case .trackedOccurrence(let occurrence):
            store.selectTrackingDetail(occurrence.offerID, occurrence: occurrence)
        case .walletExpiry(let id), .rollingBatchExpiry(let id, _), .overduePayoutCheck(let id), .estimatedPayout(let id):
            if let entitlement = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement,
               let offerID = entitlement.linkedOfferId, store.trackedCampaign(offerId: offerID) != nil {
                store.selectTrackingDetail(offerID, periodKey: entitlement.periodKey)
            }
        case .airlineValidity, .cardAnnualFee, .cardRepayment, .pendingFactConfirmation, .activeProgress:
            break
        }
    }

    private func buildMonthCells(year: Int, month: Int) -> [CalendarCellDate] {
        let cal = DRCalendar.gmt
        guard let firstOfMonth = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else {
            return []
        }
        let weekday = cal.component(.weekday, from: firstOfMonth)
        let leadingBlanks = (weekday + 5) % 7
        var cells: [CalendarCellDate] = []

        if leadingBlanks > 0, let prevMonthStart = cal.date(byAdding: .day, value: -leadingBlanks, to: firstOfMonth) {
            for offset in 0..<leadingBlanks {
                if let d = cal.date(byAdding: .day, value: offset, to: prevMonthStart) {
                    let c = cal.dateComponents([.year, .month, .day], from: d)
                    cells.append(CalendarCellDate(
                        date: CivilDate(year: c.year ?? year, month: c.month ?? month, day: c.day ?? 1),
                        isCurrentMonth: false
                    ))
                }
            }
        }

        for day in range {
            cells.append(CalendarCellDate(date: CivilDate(year: year, month: month, day: day), isCurrentMonth: true))
        }

        var nextOffset = 1
        while cells.count % 7 != 0 {
            if let lastDay = cal.date(from: DateComponents(year: year, month: month, day: range.upperBound - 1)),
               let nextDate = cal.date(byAdding: .day, value: nextOffset, to: lastDay) {
                let c = cal.dateComponents([.year, .month, .day], from: nextDate)
                cells.append(CalendarCellDate(
                    date: CivilDate(year: c.year ?? year, month: c.month ?? month, day: c.day ?? nextOffset),
                    isCurrentMonth: false
                ))
            }
            nextOffset += 1
        }
        return cells
    }
}

/// Right-hand day agenda pane for Tracking Calendar mode matching `TrackingCalendar.dc.html`.
public struct TrackingCalendarDayAgendaView: View {
    let store: WorkspaceStore
    let onOpenReminder: (String) -> Void
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, onOpenReminder: @escaping (String) -> Void) {
        self.store = store
        self.onOpenReminder = onOpenReminder
    }

    public var body: some View {
        let allEvents = store.calendarEvents()
        let selectedDay = store.selectedCalendarDay
        let dayEvents = allEvents.filter { $0.localDate == selectedDay }
        let upcomingGroups = upcomingMonthSummary(allEvents: allEvents, after: selectedDay)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(formattedDayHeading(selectedDay))
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                Text("\(dayEvents.count) 项\(relativeDaySuffix(selectedDay, today: store.referenceDate))")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if dayEvents.isEmpty {
                        Text("这天没有安排。")
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.dim)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(dayEvents, id: \.identity.stableID) { ev in
                            agendaCard(for: ev)
                        }
                    }
                }
                .drStableLegacyScrollbar()
            }
            .drStableDetailScroll(resetID: selectedDay)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .clipped()

            if !upcomingGroups.isEmpty {
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 8) {
                    Text("本月接下来")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)

                    ForEach(upcomingGroups.prefix(3), id: \.date) { item in
                        Button {
                            store.selectedCalendarDay = item.date
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(item.date.month)月\(item.date.day)日")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                                    .frame(width: 56, alignment: .leading)
                                if item.isOutlinedDot {
                                    Circle()
                                        .strokeBorder(DRColor.dim, lineWidth: 1.4)
                                        .frame(width: 6, height: 6)
                                } else {
                                    Circle()
                                        .fill(item.dotColor)
                                        .frame(width: 6, height: 6)
                                }
                                Text(item.summary)
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DRColor.paper)
        .alert("操作提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func agendaCard(for ev: CalendarEvent) -> some View {
        let isActionable: Bool = {
            if ev.isInformational { return false }
            if case .trackedOccurrence(let occ) = ev.identity {
                switch occ.kind {
                case .enrollmentWindow, .campaignDeadline:
                    return true
                case .timedDrop:
                    return ev.exactTime != nil
                case .personalReminder:
                    return false
                }
            }
            return false
        }()

        let offerName = cleanCalendarOfferName(for: ev)
        let primaryTitle = agendaPrimaryTitle(for: ev)
        let canonicalIssuer = ev.issuer.map { IssuerRegistry.canonicalName(for: $0) }
        let cardSubtitle: String = {
            if case .trackedOccurrence(let occ) = ev.identity,
               occ.kind == .timedDrop, ev.exactTime == nil,
               let row = store.trackedCampaign(offerId: occ.offerID),
               let quota = row.offer.planningRules?.periodQuota {
                let p: String = switch quota.period {
                case .daily: "今日"
                case .weekly: "本周"
                case .monthly: "本月"
                case .quarterly: "本季"
                case .yearly: "本年"
                case .total: "共"
                }
                return "\(offerName) · \(p)剩 \(quota.count) 次"
            }
            return canonicalIssuer.map { "\(offerName) · \($0)" } ?? offerName
        }()
        let trackedFitStatus: FitStatus? = {
            if case .trackedOccurrence(let occ) = ev.identity {
                return store.offerDetail(offerId: occ.offerID)?.fitStatus
            }
            return nil
        }()

        let cardBody = VStack(alignment: .leading, spacing: 10) {
            Button {
                navigateFromAgendaEvent(ev)
            } label: {
                HStack(spacing: 10) {
                    if let issuer = ev.issuer {
                        IssuerMarkView(issuer: issuer, size: 30, cornerRadius: 8)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(primaryTitle)
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(cardSubtitle)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if ev.isInformational {
                        SemanticTag("仅供参考", tone: .outlined)
                    } else if case .trackedOccurrence(let occ) = ev.identity,
                              let row = store.trackedCampaign(offerId: occ.offerID),
                              let open = row.openOccurrence, open.identity == occ, open.canConfirmNow {
                        if trackedFitStatus == .ineligible {
                            SemanticTag("不适用", tone: .neutral)
                        } else {
                            SemanticTag("待报名", tone: .warning)
                        }
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DRColor.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if case .trackedOccurrence(let occ) = ev.identity,
               let row = store.trackedCampaign(offerId: occ.offerID) {
                if isActionable {
                    if let open = row.openOccurrence, open.identity == occ, open.canConfirmNow {
                        HStack(spacing: 8) {
                            if trackedFitStatus == .eligible {
                                Button("记录已报名") {
                                    do {
                                        _ = try store.confirmOpenOccurrence(identity: occ)
                                        store.scheduleNotificationReconcile()
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                                .buttonStyle(.drCompactPrimary)
                            } else if trackedFitStatus == .pending {
                                Button("核对资格") {
                                    store.openOffer(id: occ.offerID, fromTitle: "日历")
                                }
                                .buttonStyle(.drCompactPrimary)
                            }

                            if let entry = row.offer.entries.first {
                                let mode = EntryPresentationMode.classify(entry)
                                let entryLabel = mode == .webURL ? "复制报名链接" : (mode.copyTitle(for: entry) ?? "复制入口")
                                Button(entryLabel) {
                                    copyTextToPasteboard(entry.value)
                                    store.showToast("已复制链接")
                                }
                                .buttonStyle(.drCompactSecondary)
                            }

                            Button("跳过本场") {
                                do {
                                    try store.skipOccurrence(identity: occ)
                                    store.scheduleNotificationReconcile()
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                    } else if occ.kind == .campaignDeadline && row.canRecordProgress {
                        HStack(spacing: 8) {
                            Button("查看并记录进度") {
                                store.openTrackedOffer(id: occ.offerID, fromTitle: "日历", periodKey: occ.periodKey, occurrence: occ)
                            }
                            .buttonStyle(.drCompactPrimary)
                        }
                    }

                    Button {
                        onOpenReminder(occ.offerID)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bell")
                                .font(.system(size: 12, weight: .semibold))
                            let offLabel = occ.kind == .timedDrop ? "开启开抢提醒" : "开启截止提醒"
                            Text(row.currentParticipation.reminderLevel == .off ? offLabel : "管理提醒")
                        }
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.accent)
                    }
                    .buttonStyle(.plain)
                } else if let ruleHint = secondaryRuleHint(for: ev, occ: occ, row: row) {
                    Text(ruleHint)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(2)
                }
            } else {
                HStack(spacing: 8) {
                    Button("在卡包查看") {
                        navigateFromAgendaEvent(ev)
                    }
                    .buttonStyle(.drCompactNeutral)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)

        if isActionable {
            cardBody.drElevatedCard(cornerRadius: 16)
        } else {
            cardBody.drOutlinedCard(cornerRadius: 16)
        }
    }

    private func navigateFromAgendaEvent(_ ev: CalendarEvent) {
        switch ev.identity {
        case .trackedOccurrence(let occ):
            store.openTrackedOffer(id: occ.offerID, fromTitle: "日历", periodKey: occ.periodKey, occurrence: occ)
        case .walletExpiry, .rollingBatchExpiry, .overduePayoutCheck, .estimatedPayout, .airlineValidity:
            store.openEntitlement(id: ev.identity.targetRecordID, fromTitle: "日历")
        case .cardAnnualFee(let holdingID, _), .cardRepayment(let holdingID, _):
            store.openHolding(id: holdingID, fromTitle: "日历")
        case .activeProgress:
            if let part = store.pendingProgressRoute(for: ev.identity) {
                store.openTrackedOffer(id: part.offerId, fromTitle: "日历", periodKey: part.periodKey)
            }
        case .pendingFactConfirmation:
            break
        }
    }

    private func agendaPrimaryTitle(for ev: CalendarEvent) -> String {
        let typeLabel = calendarEventTypeLabel(for: ev)
        if let exact = ev.exactTime {
            return "\(typeLabel) · \(formatCalendarHHmm(exact, timeZoneID: ev.governingTimeZoneID))"
        }
        if case .trackedOccurrence(let occ) = ev.identity, occ.kind == .timedDrop {
            return "\(typeLabel) · 全天"
        }
        return typeLabel
    }

    private func secondaryRuleHint(for ev: CalendarEvent, occ: OccurrenceIdentity, row: TrackedCampaignRow) -> String? {
        if occ.kind == .personalReminder {
            let sub = ev.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sub.isEmpty && sub != "个人提醒" && sub != "已完成" {
                return sub
            }
        }
        let needsEnrollPrefix = (row.openOccurrence?.identity.kind == .enrollmentWindow && row.openOccurrence?.canConfirmNow == true)
            ? "需先报名 · " : ""
        let core: String? = {
            if let cond = store.offerDetail(offerId: occ.offerID)?.conditionSummary.trimmingCharacters(in: .whitespacesAndNewlines),
               !cond.isEmpty, cond != "所有客户" {
                return cond
            }
            if let path = row.offer.path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                return path
            }
            let benefit = row.offer.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
            return benefit.isEmpty ? nil : benefit
        }()
        guard let core else { return needsEnrollPrefix.isEmpty ? nil : "需先报名" }
        return core.hasPrefix("需先报名") ? core : "\(needsEnrollPrefix)\(core)"
    }

    private struct UpcomingDaySummary {
        let date: CivilDate
        let dotColor: Color
        let isOutlinedDot: Bool
        let summary: String
    }

    private func upcomingEventPriority(_ ev: CalendarEvent) -> Int {
        if ev.isInformational { return 4 }
        if case .trackedOccurrence(let occ) = ev.identity {
            switch occ.kind {
            case .enrollmentWindow, .campaignDeadline: return 0
            case .timedDrop: return 1
            case .personalReminder: return 2
            }
        }
        return 0
    }

    private func upcomingMonthSummary(allEvents: [CalendarEvent], after selectedDay: CivilDate) -> [UpcomingDaySummary] {
        let future = allEvents.filter { $0.localDate > selectedDay }
        let grouped = Dictionary(grouping: future, by: \.localDate)
        return grouped.keys.sorted().map { date in
            let evs = (grouped[date] ?? []).sorted { upcomingEventPriority($0) < upcomingEventPriority($1) }
            let primary = evs.first
            let isOutlined = primary?.isInformational == true
            let color: Color = {
                guard let primary else { return DRColor.accent }
                if primary.isInformational { return DRColor.dim }
                if case .trackedOccurrence(let occ) = primary.identity {
                    switch occ.kind {
                    case .personalReminder: return DRColor.plum
                    case .timedDrop: return DRColor.accent
                    case .enrollmentWindow, .campaignDeadline: return DRColor.gold
                    }
                }
                return DRColor.gold
            }()
            let labelCounts = Dictionary(evs.map { (shortCalendarLabel(for: $0), 1) }, uniquingKeysWith: +)
            let summary = evs.map { ev -> String in
                let shortLabel = shortCalendarLabel(for: ev)
                let timeSuffix = ev.exactTime.map { " \(formatCalendarHHmm($0, timeZoneID: ev.governingTimeZoneID))" } ?? ""
                if evs.count == 1 {
                    if case .trackedOccurrence(let occ) = ev.identity, occ.kind == .personalReminder {
                        let note = ev.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let notePart = (!note.isEmpty && note != "个人提醒") ? " · \(note)" : ""
                        return "个人提醒\(timeSuffix)\(notePart)"
                    }
                    if case .trackedOccurrence(let occ) = ev.identity, occ.kind == .timedDrop {
                        return "\(shortLabel)\(timeSuffix)"
                    }
                    let name = cleanCalendarOfferName(for: ev)
                    if !name.isEmpty && !shortLabel.contains(name) {
                        return "\(name) · \(shortLabel)\(timeSuffix)"
                    }
                    return "\(shortLabel)\(timeSuffix)"
                }
                if (labelCounts[shortLabel] ?? 0) > 1 {
                    let keyword = String(cleanCalendarOfferName(for: ev).prefix(4))
                    if !keyword.isEmpty && !shortLabel.contains(keyword) {
                        return "\(keyword)\(shortLabel)\(timeSuffix)"
                    }
                }
                return "\(shortLabel)\(timeSuffix)"
            }.joined(separator: " · ")
            return UpcomingDaySummary(date: date, dotColor: color, isOutlinedDot: isOutlined, summary: summary)
        }
    }

    private func formattedDayHeading(_ day: CivilDate) -> String {
        let cal = DRCalendar.gmt
        let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        if let date = cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) {
            let wd = cal.component(.weekday, from: date)
            return "\(day.month)月\(day.day)日 \(weekdays[wd])"
        }
        return "\(day.month)月\(day.day)日"
    }

    private func relativeDaySuffix(_ day: CivilDate, today: CivilDate) -> String {
        let diff = DRCalendar.dayDistance(from: today, to: day)
        switch diff {
        case 0: return " · 今天"
        case 1: return " · 明天"
        case 2: return " · 后天"
        case let d where d > 2: return " · \(d) 天后"
        default: return ""
        }
    }
}

/// Opaque Editorial Tracking Detail view matching `Tracking.dc.html`.
/// Reminder & More / View Original actions live in the toolbar — no floating dock in content.
public struct TrackingDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    let focusedPeriodKey: String?
    let focusedOccurrence: OccurrenceIdentity?
    let onOpenOfferInDiscovery: ((String) -> Void)?
    let ui: PreviewUIActions?
    @Environment(\.isCompactDetail) private var envCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var measuredCompact = false
    @State private var errorMessage: String?
    @State private var showProgressSheet = false
    @State private var showReminderSheet = false
    @State private var showProgressLogs = false
    @State private var deliveringAward: EntitlementRecord?

    private var isCompact: Bool {
        envCompact || measuredCompact
    }

    public init(
        store: WorkspaceStore,
        offerId: String,
        focusedPeriodKey: String? = nil,
        focusedOccurrence: OccurrenceIdentity? = nil,
        onOpenOfferInDiscovery: ((String) -> Void)? = nil,
        ui: PreviewUIActions? = nil
    ) {
        self.store = store
        self.offerId = offerId
        self.focusedPeriodKey = focusedPeriodKey
        self.focusedOccurrence = focusedOccurrence
        self.onOpenOfferInDiscovery = onOpenOfferInDiscovery
        self.ui = ui
    }

    public var body: some View {
        let row = store.trackedCampaign(offerId: offerId)

        Group {
            if let row {
                let award = row.claimableAward(in: store)
                let fitStatus = store.offerDetail(offerId: row.id)?.fitStatus
                let progressLogs = row.currentParticipation.logs.filter { $0.deletedAt == nil }
                let currentPeriodKey = row.currentParticipation.periodKey
                let slotTargetPeriod = (focusedOccurrence != nil) ? focusedPeriodKey : currentPeriodKey
                let slots = store.trackingSlots(for: row, periodKey: slotTargetPeriod, focus: focusedOccurrence)
                let slotPeriodKey = slots.first?.id.periodKey
                let focusID: String? = {
                    if let focus = focusedOccurrence, slots.contains(where: { $0.id == focus }) {
                        return focus.stableID
                    }
                    if let focusedPeriodKey, let prior = row.priorPeriodNote, prior.periodKey == focusedPeriodKey {
                        return "prior-reward-\(prior.periodKey)"
                    }
                    return focusedPeriodKey
                }()

                ScrollViewReader { proxy in
                    detailScroll(row: row, slots: slots, slotPeriodKey: slotPeriodKey,
                                 currentPeriodKey: currentPeriodKey, progressLogs: progressLogs,
                                 fitStatus: fitStatus, award: award, shouldResetScroll: focusID == nil)
                    .onChange(of: focusID, initial: true) { _, target in
                        if let target { proxy.scrollTo(target) }
                    }
                    .onChange(of: offerId) { _, _ in
                        showProgressLogs = false
                    }
                }
                .background(DRColor.paper)
                .onChange(of: ui?.detailActionTrigger) { _, _ in
                    guard let action = ui?.pendingDetailAction else { return }
                    switch action {
                    case .trackingReminder(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        showReminderSheet = true
                    case .trackingProgress(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        showProgressSheet = true
                    default:
                        break
                    }
                }
                .sheet(isPresented: $showProgressSheet) {
                    ManualProgressEditorSheet(store: store, offerId: row.offer.id, offerTitle: row.offer.title)
                }
                .sheet(isPresented: $showReminderSheet) {
                    TrackingReminderSheet(store: store, offerId: row.offer.id)
                }
                .sheet(isPresented: Binding(
                    get: { deliveringAward != nil },
                    set: { if !$0 { deliveringAward = nil } }
                )) {
                    if let entitlement = deliveringAward {
                        ManualDeliverySheet(store: store, entitlement: entitlement)
                    }
                }
            }
        }
        .environment(\.isCompactDetail, isCompact)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 360 }) { measuredCompact = $0 }
        .alert("操作提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func detailScroll(
        row: TrackedCampaignRow, slots: [TrackingSlotDetail], slotPeriodKey: String?,
        currentPeriodKey: String, progressLogs: [ProgressSnapshot], fitStatus: FitStatus?, award: EntitlementRecord?,
        shouldResetScroll: Bool
    ) -> some View {
        let personalReminders = row.currentParticipation.personalReminders.filter { $0.deletedAt == nil }
        let deadlineRow = syntheticCampaignDeadlineRow(for: row, slots: slots, periodKey: slotPeriodKey ?? currentPeriodKey)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                RecordIdentityHeaderView(
                    issuer: IssuerRegistry.canonicalName(for: row.offer.issuer),
                    subtitle: "\(offerCategoryDisplay(row.offer.category)) · \(formatTrackingShortDate(row.offer.trackedAt ?? row.currentParticipation.createdAt))开始跟踪",
                    onTapIssuer: {
                        store.openInstitution(IssuerRegistry.canonicalKey(for: row.offer.issuer))
                    }
                ) {
                    if row.isStopped {
                        SemanticTag("已停止", tone: .neutral)
                    }
                }

                Text(row.offer.title)
                    .font(DRFont.detailTitle)
                    .tracking(-0.3)
                    .foregroundStyle(DRColor.ink)

                if row.isStopped {
                    Text("已停止后续跟踪，已保留历史与未结奖励。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .drElevatedCard(cornerRadius: 14)
                }

                // Current Period Card
                currentPeriodCard(row: row, fitStatus: fitStatus, award: award, progressLogs: progressLogs)
                    .id(currentPeriodKey)

                // Prior Cycle Outlined Card
                if let prior = row.priorPeriodNote {
                    priorPeriodOutlinedCard(prior, row: row)
                        .id("prior-reward-\(prior.periodKey)")
                }

                // Current Period Schedule / Slots
                if !slots.isEmpty || deadlineRow != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本期安排")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .id("slots-\(slotPeriodKey ?? currentPeriodKey)")

                        LazyVStack(spacing: 0) {
                            ForEach(Array(slots.enumerated()), id: \.element.id.stableID) { idx, slot in
                                scheduleSlotRow(slot, row: row)
                                    .id(slot.id.stableID)
                                if idx < slots.count - 1 || deadlineRow != nil {
                                    Rectangle().fill(DRColor.line).frame(height: 1)
                                }
                            }
                            if let deadlineRow {
                                syntheticDeadlineSlotView(deadlineRow)
                            }
                        }
                        .drElevatedCard(cornerRadius: 14)
                    }
                }

                // Inline Reminders Card matching Tracking.dc.html
                if !row.isStopped && !row.phases.contains(.history) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("提醒")
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                            Spacer()
                            if !personalReminders.isEmpty {
                                Button("管理") {
                                    showReminderSheet = true
                                }
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.accent)
                                .buttonStyle(.plain)
                            }
                        }

                        VStack(spacing: 0) {
                            HStack(alignment: .center, spacing: 10) {
                                Text("规则提醒 · \(ruleReminderDescription(for: row.offer))")
                                    .font(DRFont.body)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Toggle("", isOn: Binding(
                                    get: { row.currentParticipation.reminderLevel != .off },
                                    set: { on in
                                        writeSlot {
                                            try store.setReminderLevel(offerId: row.offer.id, level: on ? .normal : .off)
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.drGreenSwitch)
                            }
                            .padding(.horizontal, isCompact ? 12 : 16)
                            .padding(.vertical, 10)

                            if personalReminders.isEmpty {
                                Rectangle().fill(DRColor.line).frame(height: 1)

                                HStack(spacing: 10) {
                                    Text("个人提醒 · 未设置")
                                        .font(DRFont.body)
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Button("添加") {
                                        showReminderSheet = true
                                    }
                                    .buttonStyle(.drCompactNeutral)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, isCompact ? 12 : 16)
                                .padding(.vertical, 10)
                            } else {
                                ForEach(personalReminders, id: \.id) { pr in
                                    Rectangle().fill(DRColor.line).frame(height: 1)

                                    HStack(spacing: 10) {
                                        Text("个人提醒 · \(formatPersonalReminderDisplay(pr))")
                                            .font(DRFont.body)
                                            .foregroundStyle(pr.isActive ? DRColor.ink : DRColor.dim)
                                            .monospacedDigit()
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 8)
                                        Toggle("", isOn: Binding(
                                            get: { pr.isActive },
                                            set: { enabled in
                                                writeSlot {
                                                    try store.togglePersonalReminder(offerId: row.offer.id, id: pr.id, enabled: enabled)
                                                }
                                            }
                                        ))
                                        .labelsHidden()
                                        .toggleStyle(.drGreenSwitch)
                                    }
                                    .padding(.horizontal, isCompact ? 12 : 16)
                                    .padding(.vertical, 10)
                                }
                            }
                        }
                        .drElevatedCard(cornerRadius: 14)
                    }
                }
            }
            .padding(.horizontal, isCompact ? 16 : 36)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drStableLegacyScrollbar()
        }
        .drStableDetailScroll(resetID: offerId, shouldReset: shouldResetScroll)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .clipped()
    }

    private func currentPeriodCard(
        row: TrackedCampaignRow, fitStatus: FitStatus?, award: EntitlementRecord?, progressLogs: [ProgressSnapshot]
    ) -> some View {
        let status = periodStatus(for: row, fitStatus: fitStatus)
        let tiers = (row.offer.planningRules?.tiers ?? []).sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("本期 · \(formatTrackingPeriodRange(periodKey: row.currentParticipation.periodKey, fallback: row.periodLabel))")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                SemanticTag(status.title, tone: status.tone)
                Spacer()
            }

            if let progress = row.headlineProgress {
                let unitMatchedTiers: [SpendTier] = {
                    guard let val = progress.value else { return tiers }
                    return tiers.filter { $0.threshold.unit == val.unit }
                }()
                let nextTierInfo: (tier: SpendTier, ordinalLabel: String)? = {
                    guard !unitMatchedTiers.isEmpty else { return nil }
                    let currentMinor = progress.value?.minorUnits ?? 0
                    let index = unitMatchedTiers.firstIndex(where: { $0.threshold.minorUnits > currentMinor }) ?? (unitMatchedTiers.count - 1)
                    let ordinals = ["第一档", "第二档", "第三档", "第四档", "第五档"]
                    let ordinal = unitMatchedTiers.count > 1 ? (index < ordinals.count ? " \(ordinals[index])" : " 第\(index + 1)档") : ""
                    return (unitMatchedTiers[index], ordinal)
                }()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(progress.value.map { formattedGroupedQuantity($0) } ?? progress.label)
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()

                    if let target = nextTierInfo {
                        Text("/ \(formattedGroupedQuantity(target.tier.threshold))\(target.ordinalLabel)")
                            .font(.system(size: 14))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    } else if !row.isSpendAchieved
                                && tiers.isEmpty
                                && row.offer.planningRules?.periodQuota == nil
                                && explicitProgressRatio(in: progress.label) == nil {
                        Text("未设达标门槛")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.gold)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DRColor.sand, in: Capsule())
                    }

                    Spacer(minLength: 4)

                    let originText: String = {
                        if row.includesAutoSpendEstimate { return "按推送预估" }
                        return progress.origin == .official ? "官方进度" : "手动记录"
                    }()
                    let cutoffText = progress.cutoffDate.map { "截至 \($0.month)月\($0.day)日 · " } ?? ""
                    Text("\(cutoffText)\(originText)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }

                if !unitMatchedTiers.isEmpty, let currentVal = progress.value {
                    tieredProgressBar(current: currentVal, tiers: unitMatchedTiers)
                } else if let ratio = explicitProgressRatio(in: progress.label) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DRColor.line)
                                .frame(height: 8)
                            if ratio > 0 {
                                Capsule()
                                    .fill(DRColor.solid)
                                    .frame(width: max(6, geo.size.width * ratio), height: 8)
                            }
                        }
                    }
                    .frame(height: 8)
                }
            } else {
                Text(formatTrackingStatusLine(row.offer.path ?? row.statusText))
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
            }

            linkedAwards(for: row, periodKey: row.currentParticipation.periodKey)

            if !row.isStopped {
                let canEditProgress = row.canRecordProgress
                    || (row.headlineProgress?.isAchieved == true
                        && award == nil
                        && !row.phases.contains(.history)
                        && row.offer.category == .taskCampaign)
                HStack(spacing: 8) {
                    if canEditProgress {
                        Button("记录进度") { showProgressSheet = true }
                            .buttonStyle(.drCompactPrimary)
                    } else if award == nil, row.openOccurrence == nil {
                        entry(for: row, prominent: false)
                    }
                    if !progressLogs.isEmpty {
                        Button(showProgressLogs ? "收起依据" : "查看依据") {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                showProgressLogs.toggle()
                            }
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                }
            }

            if showProgressLogs && !progressLogs.isEmpty {
                VStack(spacing: 0) {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    ForEach(Array(progressLogs.reversed().enumerated()), id: \.element.id) { idx, snap in
                        HStack(spacing: 8) {
                            Text(snap.label)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.ink)
                            Spacer()
                            Text(snap.isAutoSpendDelta ? "推送自动" : (snap.origin == .official ? "官方" : "手动记录"))
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                            if let cutoff = snap.cutoffDate {
                                Text("\(cutoff.month)月\(cutoff.day)日")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 8)
                        if idx < progressLogs.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drElevatedCard(cornerRadius: 16)
    }

    private func tieredProgressBar(current: ScaledQuantity, tiers: [SpendTier]) -> some View {
        let sorted = tiers.sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        let maxThreshold = max(1, sorted.last?.threshold.minorUnits ?? 1)
        let fillFraction = min(1.0, max(0.0, Double(current.minorUnits) / Double(maxThreshold)))

        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DRColor.line)
                        .frame(height: 8)
                    if fillFraction > 0 {
                        Capsule()
                            .fill(DRColor.solid)
                            .frame(width: max(6, geo.size.width * fillFraction), height: 8)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: fillFraction)
                    }

                    ForEach(Array(sorted.enumerated()), id: \.offset) { _, tier in
                        let pos = min(1.0, max(0.0, Double(tier.threshold.minorUnits) / Double(maxThreshold)))
                        let tickX = max(0, min(geo.size.width - 2, geo.size.width * pos - 1))
                        Rectangle()
                            .fill(DRColor.dim)
                            .frame(width: 2, height: 14)
                            .offset(x: tickX)
                    }
                }
            }
            .frame(height: 14)

            GeometryReader { geo in
                let maxLabelWidth = max(60, geo.size.width / CGFloat(max(sorted.count, 1)) - 8)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(sorted.enumerated()), id: \.offset) { _, tier in
                        let frac = min(1.0, max(0.0, Double(tier.threshold.minorUnits) / Double(maxThreshold)))
                        let labelText = "\(formattedGroupedQuantity(tier.threshold)) · 得 \(tier.reward)"
                        let labelAlignment: Alignment = frac >= 0.99 ? .trailing : (frac <= 0.12 ? .leading : .center)
                        let labelView = Text(labelText)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: maxLabelWidth, alignment: labelAlignment)
                            .help(labelText)

                        if frac >= 0.99 {
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                labelView
                            }
                            .frame(width: geo.size.width, height: 16, alignment: .trailing)
                        } else if frac <= 0.12 {
                            labelView
                                .frame(height: 16, alignment: .leading)
                                .offset(x: max(0, geo.size.width * frac - 6))
                        } else {
                            let halfWidth = maxLabelWidth / 2
                            let clampedX = min(max(halfWidth, geo.size.width * frac), max(halfWidth, geo.size.width - halfWidth))
                            labelView
                                .position(x: clampedX, y: 8)
                        }
                    }
                }
            }
            .frame(height: 16)
            .clipped()
        }
    }

    private static let detailProgressRatioRegex = try! NSRegularExpression(
        pattern: #"(\d[\d,]*(?:\.\d+)?)\s*(?:次|笔|单|天|元|点|里程)?\s*/\s*(?:¥|\$|HK\$)?\s*(\d[\d,]*(?:\.\d+)?)"#
    )

    private static let detailISODateRegex = try! NSRegularExpression(pattern: #"\b\d{4}-(\d{2})-(\d{2})\b"#)

    private func explicitProgressRatio(in label: String) -> Double? {
        let ns = label as NSString
        guard let match = Self.detailProgressRatioRegex.firstMatch(in: label, range: NSRange(location: 0, length: ns.length)),
              let num = Double(ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")),
              let den = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")),
              den > 0 else {
            return nil
        }
        return min(1.0, max(0.0, num / den))
    }

    private func formatTrackingStatusLine(_ raw: String) -> String {
        let ns = raw as NSString
        let matches = Self.detailISODateRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }
        var result = raw
        for match in matches.reversed() {
            guard match.numberOfRanges == 3,
                  let fullRange = Range(match.range, in: result),
                  let mRange = Range(match.range(at: 1), in: result),
                  let dRange = Range(match.range(at: 2), in: result),
                  let m = Int(result[mRange]),
                  let d = Int(result[dRange]) else { continue }
            result.replaceSubrange(fullRange, with: "\(m)月\(d)日")
        }
        return result
    }

    private func priorPeriodOutlinedCard(_ prior: PriorPeriodInlineNote, row: TrackedCampaignRow) -> some View {
        let awards = store.linkedEntitlements(offerId: row.id, periodKey: prior.periodKey)
        let monthParts = prior.periodKey.split(separator: "-")
        let heading: String = {
            if monthParts.count == 2, let m = Int(monthParts[1]) {
                return "\(m)月 · 已达标"
            }
            return prior.label
        }()
        let subtitle: String = {
            let valuePart = prior.valueDisplay?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedLabel = prior.label
                .replacingOccurrences(of: "上期（", with: "")
                .replacingOccurrences(of: "）· ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rewardPart: String? = {
                if let valuePart, !valuePart.isEmpty {
                    return valuePart
                }
                return cleanedLabel.isEmpty ? nil : cleanedLabel
            }()
            let payoutPart: String? = {
                if let est = prior.estimatedPayoutText?.trimmingCharacters(in: .whitespacesAndNewlines), !est.isEmpty {
                    return est
                }
                return prior.isClaimable ? nil : "仅供参考"
            }()
            return [rewardPart, payoutPart]
                .compactMap { $0 }
                .filter { !$0.isEmpty && $0 != prior.statusText }
                .joined(separator: " · ")
        }()

        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(heading)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    SemanticTag(prior.statusText, tone: .warning)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            if let firstAward = awards.first {
                Button(prior.isClaimable || firstAward.state == .claimable ? "确认已领取" : "确认已到账") {
                    if prior.isClaimable || firstAward.state == .claimable {
                        writeSlot {
                            try store.recordManualClaim(entitlementId: firstAward.id, expectedPayoutDeadline: nil)
                            store.scheduleNotificationReconcile()
                        }
                    } else if firstAward.state == .promised {
                        deliveringAward = firstAward
                    } else {
                        store.openEntitlement(id: firstAward.id, fromTitle: "跟踪")
                    }
                }
                .buttonStyle(.drCompactNeutral)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drOutlinedCard(cornerRadius: 16)
    }

    private struct SyntheticDeadlineRow {
        let date: CivilDate
        let timing: String
        let statusText: String
        let statusColor: Color
        let isUpcoming: Bool
    }

    private func syntheticCampaignDeadlineRow(
        for row: TrackedCampaignRow,
        slots: [TrackingSlotDetail],
        periodKey: String
    ) -> SyntheticDeadlineRow? {
        guard !slots.contains(where: { $0.id.kind == .campaignDeadline }),
              let rawDeadline = row.offer.deadline,
              let parsed = CalendarPlanner.parseDeadline(rawDeadline) else {
            return nil
        }
        let zone = CalendarPlanner.governingTimeZone(for: row.offer)
        let deadlineDate: CivilDate
        let exactTime: Date?
        switch parsed {
        case .dateOnly(let civil):
            deadlineDate = civil
            exactTime = nil
        case .timed(let instant):
            deadlineDate = CalendarPlanner.civilDate(of: instant, in: zone)
            exactTime = instant
        }
        if let bounds = CalendarPlanner.periodBounds(for: periodKey),
           deadlineDate < bounds.start || deadlineDate > bounds.end {
            return nil
        }
        let timing = exactTime.map { "达标截止 · \(formatCalendarHHmm($0, timeZoneID: zone.identifier))" } ?? "达标截止"
        let diff = calendarDaysBetween(store.referenceDate, deadlineDate) ?? 0
        let statusText: String
        let statusColor: Color
        if diff > 0 {
            statusText = "还剩 \(diff) 天"
            statusColor = diff <= 3 ? DRColor.gold : DRColor.dim
        } else if diff == 0 {
            statusText = "今天截止"
            statusColor = DRColor.gold
        } else {
            statusText = "已截止"
            statusColor = DRColor.dim
        }
        return SyntheticDeadlineRow(date: deadlineDate, timing: timing, statusText: statusText, statusColor: statusColor, isUpcoming: diff >= 0)
    }

    private func syntheticDeadlineSlotView(_ item: SyntheticDeadlineRow) -> some View {
        let circleColor = item.isUpcoming ? DRColor.accent : DRColor.dim
        return Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Circle()
                            .strokeBorder(circleColor, lineWidth: 1.5)
                            .frame(width: 20, height: 20)

                        Text("\(item.date.month)月\(item.date.day)日")
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 4)

                        Text(item.statusText)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(item.statusColor)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(item.timing)
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 28)
                }
            } else {
                HStack(spacing: 12) {
                    Circle()
                        .strokeBorder(circleColor, lineWidth: 1.5)
                        .frame(width: 20, height: 20)

                    Text("\(item.date.month)月\(item.date.day)日")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 58, alignment: .leading)

                    Text(item.timing)
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(item.statusText)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(item.statusColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, isCompact ? 12 : 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func slotStatusIcon(isDone: Bool, isPending: Bool) -> some View {
        if isDone {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DRColor.good)
                .frame(width: 20, height: 20)
                .background(DRColor.mint, in: Circle())
        } else {
            Circle()
                .strokeBorder(isPending ? DRColor.accent : DRColor.dim, lineWidth: 1.5)
                .frame(width: 20, height: 20)
        }
    }

    private func scheduleSlotRow(_ slot: TrackingSlotDetail, row: TrackedCampaignRow) -> some View {
        let slotDate = slot.occurrence.localDate
        let isEnrollment = slot.id.kind == .enrollmentWindow
        let isDone = slot.state == .enrolled
        let statusText: (String, Color) = switch slot.state {
        case .enrolled: (isEnrollment ? "已报名" : "已确认", DRColor.good)
        case .pending: (isEnrollment ? "待报名" : "待开抢", DRColor.gold)
        case .upcoming: ("尚未开放", DRColor.dim)
        case .needsVerification: ("待核对", DRColor.gold)
        case .skipped: ("已跳过", DRColor.dim)
        case .expired: (isEnrollment ? "已截止" : "已开抢", DRColor.dim)
        case .stopped: ("已停止", DRColor.dim)
        case .ineligible: ("不适用", DRColor.dim)
        case .quotaReached: ("已达上限", DRColor.dim)
        }

        return VStack(alignment: .leading, spacing: 8) {
            if isCompact {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        slotStatusIcon(isDone: isDone, isPending: slot.state == .pending)

                        Text("\(slotDate.month)月\(slotDate.day)日")
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 4)

                        Text(statusText.0)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(statusText.1)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(slotTiming(slot.occurrence, offer: row.offer))
                        .font(DRFont.body)
                        .foregroundStyle(slot.state == .skipped ? DRColor.dim : DRColor.ink)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 28)
                }
            } else {
                HStack(spacing: 12) {
                    slotStatusIcon(isDone: isDone, isPending: slot.state == .pending)

                    Text("\(slotDate.month)月\(slotDate.day)日")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 58, alignment: .leading)

                    Text(slotTiming(slot.occurrence, offer: row.offer))
                        .font(DRFont.body)
                        .foregroundStyle(slot.state == .skipped ? DRColor.dim : DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(statusText.0)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(statusText.1)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if slot.state == .pending || slot.state == .needsVerification || slot.canSkip || slot.canRestore {
                DetailActionGroup(alignment: .leading) {
                    if slot.state == .pending && (isEnrollment || slot.id.kind == .timedDrop) {
                        entry(for: row, prominent: false)
                        Button(isEnrollment ? "我已报名" : "记录已参与") {
                            writeSlot { _ = try store.confirmOpenOccurrence(identity: slot.id) }
                        }
                        .buttonStyle(.drCompactPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                    } else if slot.state == .needsVerification || slot.state == .ineligible {
                        Button(slot.occurrence.requiresEnrollmentVerification ? "核对报名方式" : "核对资格") {
                            openOriginalOffer(row.id)
                        }
                        .buttonStyle(.drCompactNeutral)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    if slot.canSkip {
                        Button("跳过本场") { writeSlot { try store.skipOccurrence(identity: slot.id) } }
                            .buttonStyle(.drCompactNeutral)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if slot.canRestore {
                        Button("恢复本场") { writeSlot { try store.restoreSkippedOccurrence(identity: slot.id) } }
                            .buttonStyle(.drCompactNeutral)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.leading, isCompact ? 0 : 32)
            }
        }
        .padding(.horizontal, isCompact ? 12 : 16)
        .padding(.vertical, 10)
        .opacity(slot.state == .skipped ? 0.72 : 1.0)
        .background(focusedOccurrence == slot.id && slot.state != .skipped ? DRColor.tint : .clear)
        .accessibilityIdentifier("tracking.slot.\(slot.id.stableID)")
    }

    private func slotTiming(_ occurrence: TrackedOccurrence, offer: OfferRecord) -> String {
        let kind: String = switch occurrence.identity.kind {
        case .enrollmentWindow:
            "报名截止"
        case .campaignDeadline:
            "达标截止"
        case .timedDrop:
            occurrence.exactTime != nil ? "开抢时间" : "可参与场次"
        case .personalReminder:
            "个人提醒"
        }
        guard let time = occurrence.exactTime else {
            return occurrence.identity.kind == .timedDrop ? "\(kind) · 全天" : kind
        }
        let zone = TimeZone(identifier: occurrence.governingTimeZoneID) ?? CalendarPlanner.governingTimeZone(for: offer)
        return "\(kind) · \(formatCalendarHHmm(time, timeZone: zone))"
    }

    @ViewBuilder private func entry(for row: TrackedCampaignRow, prominent: Bool) -> some View {
        if let entry = row.offer.entries.first {
            EntrySplitActionControl(
                entry: entry,
                prominent: prominent,
                compact: true,
                onCopied: { message, url in store.showToast(message, openURL: url) },
                posterImageURL: store.posterImageURL(for: row.offer),
                onOpenPoster: { openOriginalOffer(row.id) }
            )
        }
    }

    private func writeSlot(_ action: () throws -> Void) {
        do {
            try action()
            store.scheduleNotificationReconcile()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openOriginalOffer(_ id: String) {
        if let onOpenOfferInDiscovery {
            onOpenOfferInDiscovery(id)
        } else {
            store.openOffer(id: id, fromTitle: "跟踪")
        }
    }

    private func periodStatus(for row: TrackedCampaignRow, fitStatus: FitStatus?) -> (title: String, tone: SemanticTag.Tone) {
        if row.isStopped { return ("已停止", .neutral) }
        if row.isHistoryOnly { return ("本期已结束", .neutral) }
        if let occurrence = row.openOccurrence {
            switch occurrence.enrollmentState {
            case .enrolled: return ("已报名", .positive)
            case .skipped: return ("已跳过", .neutral)
            case .notEnrolled:
                if fitStatus == .ineligible { return ("不适用", .neutral) }
                return (fitStatus == .pending ? "待核对" : "待报名", .warning)
            }
        }
        let currentAwards = store.linkedEntitlements(offerId: row.id, periodKey: row.currentParticipation.periodKey)
        if currentAwards.contains(where: { $0.state == .claimable }) { return ("待领取", .warning) }
        if currentAwards.contains(where: { $0.state == .promised }) || row.phases.contains(.promised) { return ("待发放", .warning) }
        if row.isSpendAchieved { return ("已达标", .positive) }
        if row.phases.contains(.claimable) { return ("待领取", .warning) }
        if row.phases.contains(.inProgress) { return ("进行中", .accent) }
        return (row.statusText, .neutral)
    }

    private func linkedAwards(for row: TrackedCampaignRow, periodKey: String) -> some View {
        ForEach(store.linkedEntitlements(offerId: row.id, periodKey: periodKey), id: \.id) { award in
            Button {
                store.openEntitlement(id: award.id, fromTitle: "跟踪")
            } label: {
                Label(award.title, systemImage: "wallet.bifold")
            }
            .buttonStyle(.drCompactNeutral)
        }
    }
}

private func formatTrackingShortDate(_ raw: String) -> String {
    let prefix = String(raw.prefix(10))
    let parts = prefix.split(separator: "-")
    if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
        return "\(m)月\(d)日"
    }
    return raw
}

private func formatCalendarHHmm(_ date: Date, timeZoneID: String) -> String {
    let zone = TimeZone(identifier: timeZoneID) ?? .current
    return formatCalendarHHmm(date, timeZone: zone)
}

private func formatCalendarHHmm(_ date: Date, timeZone: TimeZone) -> String {
    let comps = DRCalendar.gregorian.dateComponents(in: timeZone, from: date)
    return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
}

private func formatTrackingDateWithOptionalTime(_ raw: String, slotKey: String? = nil, offer: OfferRecord? = nil) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let zone = offer.map { CalendarPlanner.governingTimeZone(for: $0) } ?? .current

    if let parsed = CalendarPlanner.parseDeadline(trimmed) {
        switch parsed {
        case .timed(let instant):
            let civil = CalendarPlanner.civilDate(of: instant, in: zone)
            return "\(civil.month)月\(civil.day)日 \(formatCalendarHHmm(instant, timeZone: zone))"
        case .dateOnly(let civil):
            if let slotKey, let atIdx = slotKey.firstIndex(of: "@") {
                let timePart = String(slotKey[slotKey.index(after: atIdx)...])
                if !timePart.isEmpty {
                    return "\(civil.month)月\(civil.day)日 \(timePart)"
                }
            }
            return "\(civil.month)月\(civil.day)日"
        }
    }

    if let slotKey, let atIdx = slotKey.firstIndex(of: "@") {
        let datePart = String(slotKey[..<atIdx])
        let timePart = String(slotKey[slotKey.index(after: atIdx)...])
        if let civil = CivilDate(isoString: datePart) {
            return timePart.isEmpty ? "\(civil.month)月\(civil.day)日" : "\(civil.month)月\(civil.day)日 \(timePart)"
        }
    }

    if trimmed.count >= 16, let civil = CivilDate(isoString: String(trimmed.prefix(10))) {
        let idx10 = trimmed.index(trimmed.startIndex, offsetBy: 10)
        let sep = trimmed[idx10]
        if sep == " " || sep == "T" {
            let timeStart = trimmed.index(after: idx10)
            let timeEnd = trimmed.index(timeStart, offsetBy: 5, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
            let hhmm = String(trimmed[timeStart..<timeEnd])
            if hhmm.contains(":") {
                return "\(civil.month)月\(civil.day)日 \(hhmm)"
            }
        }
        return "\(civil.month)月\(civil.day)日"
    }

    return formatTrackingShortDate(trimmed)
}

private func cleanCalendarOfferName(for ev: CalendarEvent) -> String {
    var name = ev.title
    if let rawIssuer = ev.issuer, !rawIssuer.isEmpty {
        let canonical = IssuerRegistry.canonicalName(for: rawIssuer)
        for prefix in ["\(rawIssuer) · ", "\(canonical) · ", "\(rawIssuer)·", "\(canonical)·"] {
            if name.hasPrefix(prefix) {
                name = String(name.dropFirst(prefix.count))
                break
            }
        }
    }
    return name.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func shortCalendarLabel(for ev: CalendarEvent) -> String {
    if ev.isInformational { return "预计发放" }
    switch ev.identity {
    case .trackedOccurrence(let occ):
        switch occ.kind {
        case .personalReminder:
            let sub = ev.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!sub.isEmpty && sub != "已完成") ? sub : "个人提醒"
        case .timedDrop:
            return shortTimedDropLabel(for: ev)
        case .enrollmentWindow:
            return "报名截止"
        case .campaignDeadline:
            return "达标截止"
        }
    case .overduePayoutCheck:
        return "未发复查"
    default:
        return ev.subtitle
    }
}

private func shortTimedDropLabel(for ev: CalendarEvent) -> String {
    let name = cleanCalendarOfferName(for: ev)
    guard !name.isEmpty else { return "开抢场次" }
    if name.contains("开抢") {
        return String(name.prefix(6))
    }
    var stem = name
    for filler in ["每周一", "每周二", "每周三", "每周四", "每周五", "每周六", "每周日",
                   "周一", "周二", "周三", "周四", "周五", "周六", "周日", "每日", "每月", "限时"] {
        if stem.hasPrefix(filler), stem.count > filler.count + 1 {
            stem = String(stem.dropFirst(filler.count))
            break
        }
    }
    for marker in ["立减", "满减", "满", "买一", "折", "领券"] {
        if let range = stem.range(of: marker) {
            let prefix = String(stem[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if prefix.count >= 2 {
                stem = prefix
                break
            }
        }
    }
    var short = ""
    let stopSet = CharacterSet.decimalDigits.union(.whitespaces)
    for ch in stem {
        if short.count >= 2 && String(ch).rangeOfCharacter(from: stopSet) != nil {
            break
        }
        short.append(ch)
        if short.count >= 5 { break }
    }
    if short.isEmpty {
        short = String(name.prefix(5))
    }
    let suffix = ev.exactTime != nil ? "开抢" : "场次"
    return "\(short)\(suffix)"
}

private func calendarEventTypeLabel(for ev: CalendarEvent) -> String {
    if ev.isInformational { return "预计发放" }
    switch ev.identity {
    case .trackedOccurrence(let occ):
        switch occ.kind {
        case .enrollmentWindow: return "报名截止"
        case .campaignDeadline: return "达标截止"
        case .timedDrop: return ev.exactTime != nil ? "定时开抢" : "可参与场次"
        case .personalReminder: return "个人提醒"
        }
    case .walletExpiry:
        return ev.subtitle.isEmpty ? "权益到期" : ev.subtitle
    case .rollingBatchExpiry:
        return "点数滚动过期"
    case .overduePayoutCheck:
        return "最晚发放截止"
    case .airlineValidity:
        return "里程到期"
    case .cardAnnualFee:
        return "年费收取"
    case .cardRepayment:
        return "账单还款"
    case .estimatedPayout:
        return "预计发放"
    case .pendingFactConfirmation:
        return "待确认入账"
    case .activeProgress:
        return "活动进度"
    }
}

private func formatTrackingPeriodLabel(_ raw: String) -> String {
    let parts = raw.split(separator: "-")
    if parts.count == 2, let m = Int(parts[1]) {
        return "\(m)月"
    }
    return raw
}

private func formatTrackingPeriodRange(periodKey: String, fallback: String) -> String {
    if let bounds = CalendarPlanner.periodBounds(for: periodKey) {
        if bounds.start == bounds.end {
            return "\(bounds.start.month)月\(bounds.start.day)日"
        }
        if bounds.start.year == bounds.end.year && bounds.start.month == bounds.end.month {
            return "\(bounds.start.month)月\(bounds.start.day)日 – \(bounds.end.day)日"
        }
        if bounds.start.year == bounds.end.year {
            return "\(bounds.start.month)月\(bounds.start.day)日 – \(bounds.end.month)月\(bounds.end.day)日"
        }
    }
    return formatTrackingPeriodLabel(fallback)
}

private func calendarDaysBetween(_ from: CivilDate, _ to: CivilDate) -> Int? {
    DRCalendar.dayDistance(from: from, to: to)
}

private func ruleReminderDescription(for offer: OfferRecord) -> String {
    let planning = offer.planningRules
    if planning?.dropSchedule != nil {
        return "开抢前 10 分钟"
    }
    if let enrollRaw = planning?.enrollmentDeadline, !enrollRaw.isEmpty {
        if case .timed = CalendarPlanner.parseDeadline(enrollRaw) {
            return "报名截止前 1 天、1 小时"
        }
        return "报名截止前 1 天"
    }
    if planning?.enrollmentMode == .manual {
        return "报名截止前 1 天"
    }
    if let deadlineRaw = offer.deadline, let parsed = CalendarPlanner.parseDeadline(deadlineRaw) {
        switch parsed {
        case .timed:
            return offer.category == .taskCampaign ? "达标截止前 1 天、1 小时" : "截止前 1 天、1 小时"
        case .dateOnly:
            return offer.category == .taskCampaign ? "达标截止前 1 天" : "截止前 1 天"
        }
    }
    return "按活动节点提醒"
}

private func formatPersonalReminderTimeOnly(_ pr: PersonalReminderTime) -> String {
    let zone = TimeZone(identifier: pr.timeZone) ?? .current
    if let fireDate = ISO8601Timestamp.date(from: pr.fireAt) {
        let civil = CalendarPlanner.civilDate(of: fireDate, in: zone)
        return "\(civil.month)月\(civil.day)日 \(formatCalendarHHmm(fireDate, timeZone: zone))"
    }
    return formatTrackingDateWithOptionalTime(pr.fireAt)
}

private func formatPersonalReminderDisplay(_ pr: PersonalReminderTime) -> String {
    let timeText = formatPersonalReminderTimeOnly(pr)
    if let label = pr.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
        return "\(timeText) \(label)"
    }
    return timeText
}

// MARK: - Tracking Sheets (Opaque Surfaces)

public struct ManualProgressEditorSheet: View {
    private enum UnitMode: String, CaseIterable, Identifiable {
        case monetary
        case count

        var id: String { rawValue }
    }

    let store: WorkspaceStore
    let offerId: String
    let offerTitle: String
    private let currencyUnit: MeasureUnit
    private let hasSubjectCard: Bool
    private let canEditTarget: Bool
    private let officialTiers: [SpendTier]
    private let hadExistingTiers: Bool
    private let hadHeadlineProgress: Bool
    private let initialTargetQuantity: ScaledQuantity?
    private let initialProgressQuantity: ScaledQuantity?
    private let initialMarkAchieved: Bool
    private let initialAutoSpendEnabled: Bool
    @State private var editingParticipationID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var unitMode: UnitMode
    @State private var amountText: String
    @State private var countValue: Int
    @State private var targetAmountText: String
    @State private var targetCountText: String
    @State private var markAchieved: Bool
    @State private var label = ""
    @State private var cutoffDate: Date
    @State private var autoSpendEnabled: Bool
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, offerId: String, offerTitle: String) {
        let tracked = store.trackedCampaign(offerId: offerId)
        let today = tracked.flatMap { row in
            row.currentParticipation.subjectHoldingId == nil ? nil : store.referenceDate(in: CalendarPlanner.governingTimeZone(for: row.offer).identifier)
        } ?? store.referenceDate
        let defaultDate = today.date(in: TimeZone.current.identifier) ?? Date()
        self.init(store: store, offerId: offerId, offerTitle: offerTitle, cutoffDate: defaultDate)
    }

    init(store: WorkspaceStore, offerId: String, offerTitle: String, cutoffDate: Date) {
        self.store = store
        self.offerId = offerId
        self.offerTitle = offerTitle
        _cutoffDate = State(initialValue: cutoffDate)

        let tracked = store.trackedCampaign(offerId: offerId)
        _editingParticipationID = State(initialValue: tracked?.currentParticipation.id)
        let sortedTiers = (tracked?.offer.planningRules?.tiers ?? []).sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        self.officialTiers = sortedTiers
        self.hadExistingTiers = !sortedTiers.isEmpty
        self.hasSubjectCard = tracked?.currentParticipation.subjectHoldingId != nil
        self.canEditTarget = sortedTiers.count <= 1 && sortedTiers.first?.rewardQuantity == nil
        self.hadHeadlineProgress = tracked?.headlineProgress != nil
        self.initialProgressQuantity = tracked?.headlineProgress?.value
        self.initialTargetQuantity = sortedTiers.count == 1 ? sortedTiers.first?.threshold : nil
        let isCurrentlyAchieved = tracked?.headlineProgress?.isAchieved == true
        self.initialMarkAchieved = isCurrentlyAchieved
        _markAchieved = State(initialValue: isCurrentlyAchieved)

        let initialAuto: Bool = if let explicit = tracked?.offer.planningRules?.autoTrackSpendProgress {
            explicit
        } else {
            !sortedTiers.isEmpty
        }
        self.initialAutoSpendEnabled = initialAuto
        _autoSpendEnabled = State(initialValue: initialAuto)

        let existingValue = tracked?.headlineProgress?.value
        let tierUnit = sortedTiers.first?.threshold.unit
        let detectedUnit = existingValue?.unit ?? tierUnit

        let resolvedCurrency: MeasureUnit = switch detectedUnit {
        case .usd: .usd
        case .hkd: .hkd
        default: .cny
        }
        self.currencyUnit = resolvedCurrency

        let startsMonetary: Bool = switch detectedUnit {
        case .cny, .usd, .hkd: true
        default: false
        }
        _unitMode = State(initialValue: startsMonetary ? .monetary : .count)

        if let val = existingValue, val.unit == .cny || val.unit == .usd || val.unit == .hkd {
            _amountText = State(initialValue: Self.plainDecimalString(minorUnits: val.minorUnits))
        } else {
            _amountText = State(initialValue: "")
        }

        if let val = existingValue, val.unit == .count {
            _countValue = State(initialValue: max(0, Int((Double(val.minorUnits) / 100.0).rounded())))
        } else {
            _countValue = State(initialValue: 1)
        }

        if let singleTarget = sortedTiers.count == 1 ? sortedTiers.first?.threshold : nil {
            if singleTarget.unit == .cny || singleTarget.unit == .usd || singleTarget.unit == .hkd {
                _targetAmountText = State(initialValue: Self.plainDecimalString(minorUnits: singleTarget.minorUnits))
                _targetCountText = State(initialValue: "")
            } else if singleTarget.unit == .count {
                _targetAmountText = State(initialValue: "")
                _targetCountText = State(initialValue: "\(max(0, Int((Double(singleTarget.minorUnits) / 100.0).rounded())))")
            } else {
                _targetAmountText = State(initialValue: "")
                _targetCountText = State(initialValue: "")
            }
        } else {
            _targetAmountText = State(initialValue: "")
            _targetCountText = State(initialValue: "")
        }
    }

    private static func plainDecimalString(minorUnits: Int64) -> String {
        let whole = minorUnits / 100
        let frac = abs(minorUnits % 100)
        if frac == 0 {
            return "\(whole)"
        }
        if frac % 10 == 0 {
            return "\(whole).\(frac / 10)"
        }
        return String(format: "%lld.%02lld", whole, frac)
    }

    private var currencySymbol: String {
        switch currencyUnit {
        case .usd: return "$"
        case .hkd: return "HK$"
        default: return "¥"
        }
    }

    private var parsedAmount: Double? {
        let cleaned = amountText
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "HK$", with: "")
            .replacingOccurrences(of: "$", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value >= 0 else { return nil }
        return value
    }

    private var trimmedTargetText: String {
        let raw = unitMode == .monetary ? targetAmountText : targetCountText
        return raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "HK$", with: "")
            .replacingOccurrences(of: "$", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedTargetQuantity: ScaledQuantity? {
        let cleaned = trimmedTargetText
        guard !cleaned.isEmpty else { return nil }
        switch unitMode {
        case .monetary:
            guard let value = Double(cleaned), value > 0 else { return nil }
            return ScaledQuantity(minorUnits: Int64((value * 100).rounded()), unit: currencyUnit)
        case .count:
            guard let value = Int(cleaned), value > 0 else { return nil }
            return ScaledQuantity(minorUnits: Int64(value) * 100, unit: .count)
        }
    }

    private var hasInvalidTargetInput: Bool {
        canEditTarget && !trimmedTargetText.isEmpty && parsedTargetQuantity == nil
    }

    private var effectiveTargetQuantity: ScaledQuantity? {
        if canEditTarget {
            return parsedTargetQuantity
        }
        let activeUnit: MeasureUnit = unitMode == .monetary ? currencyUnit : .count
        return officialTiers.filter { $0.threshold.unit == activeUnit }.last?.threshold ?? officialTiers.last?.threshold
    }

    private var currentEnteredQuantity: ScaledQuantity? {
        switch unitMode {
        case .monetary:
            guard let amount = parsedAmount else { return nil }
            return ScaledQuantity(minorUnits: Int64((amount * 100).rounded()), unit: currencyUnit)
        case .count:
            return ScaledQuantity(minorUnits: Int64(countValue) * 100, unit: .count)
        }
    }

    private var liveTargetStatus: (text: String, isAchieved: Bool)? {
        guard let target = effectiveTargetQuantity,
              let cur = currentEnteredQuantity,
              cur.unit == target.unit else { return nil }
        if cur.minorUnits >= target.minorUnits {
            return ("已达标 ✓", true)
        }
        let gap = ScaledQuantity(minorUnits: target.minorUnits - cur.minorUnits, unit: target.unit)
        return ("还差 \(formattedGroupedQuantity(gap))", false)
    }

    private var showsAutoSpendToggle: Bool {
        hasSubjectCard && effectiveTargetQuantity != nil
    }

    private var showsMarkAchievedToggle: Bool {
        effectiveTargetQuantity == nil || markAchieved
    }

    private var autoLabelPreview: String {
        switch unitMode {
        case .monetary:
            if let amount = parsedAmount {
                let qty = ScaledQuantity(minorUnits: Int64((amount * 100).rounded()), unit: currencyUnit)
                return "已累计 \(formattedGroupedQuantity(qty))"
            }
            return markAchieved ? "已达标" : "已累计 \(currencySymbol)0"
        case .count:
            return "已记 \(countValue) 笔"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("记录当期进度")
                .font(DRFont.sheetTitle)

            Text(offerTitle)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            CompactCapsuleSegmentedControl(
                accessibilityLabel: "单位",
                options: UnitMode.allCases,
                selection: $unitMode
            ) { mode in
                switch mode {
                case .monetary: "金额 (\(currencySymbol))"
                case .count: "笔数 / 次"
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                if unitMode == .monetary {
                    HStack(spacing: 8) {
                        Text("当前累计")
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                        Spacer()
                        HStack(spacing: 4) {
                            Text(currencySymbol)
                                .font(DRFont.metric)
                                .foregroundStyle(DRColor.dim)
                            TextField("金额", text: $amountText, prompt: Text("0"))
                                .labelsHidden()
                                .font(DRFont.metric)
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 140)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("快捷累加")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        Spacer()
                        ForEach([100, 500, 1000], id: \.self) { step in
                            let formattedStep = step.formatted(.number.grouping(.automatic))
                            Button("+\(currencySymbol)\(formattedStep)") {
                                addMonetaryIncrement(Double(step))
                            }
                            .buttonStyle(.drFlatChip)
                        }
                    }
                } else {
                    HStack {
                        Text("当前累计")
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                        Spacer()
                        Stepper(value: $countValue, in: 0...9999) {
                            Text("\(countValue) 笔")
                                .font(DRFont.metric)
                                .foregroundStyle(DRColor.ink)
                                .monospacedDigit()
                        }
                    }
                }

                if canEditTarget {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Text("达标目标")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                            if let status = liveTargetStatus {
                                Text(verbatim: status.text)
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(status.isAchieved ? DRColor.good : DRColor.accent)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        if unitMode == .monetary {
                            HStack(spacing: 4) {
                                Text(currencySymbol)
                                    .font(DRFont.metric)
                                    .foregroundStyle(DRColor.dim)
                                TextField("达标目标", text: $targetAmountText, prompt: Text("选填"))
                                    .labelsHidden()
                                    .font(DRFont.calloutStrong)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 140)
                            }
                        } else {
                            HStack(spacing: 4) {
                                TextField("目标笔数", text: $targetCountText, prompt: Text("选填"))
                                    .labelsHidden()
                                    .font(DRFont.calloutStrong)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 84)
                                Text("笔")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                            }
                        }
                    }
                } else if !officialTiers.isEmpty {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    HStack(spacing: 8) {
                        let tierText = officialTiers.map { formattedGroupedQuantity($0.threshold) }.joined(separator: " / ")
                        Text(verbatim: "目标档位 \(tierText)")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if let status = liveTargetStatus {
                            Text(verbatim: status.text)
                                .font(DRFont.captionStrong)
                                .foregroundStyle(status.isAchieved ? DRColor.good : DRColor.accent)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .padding(12)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("补充说明")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                    TextField("补充说明", text: $label, prompt: Text("选填，留空自动记为「\(autoLabelPreview)」"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("截至日期")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                    Spacer()
                    DatePicker("截至日期", selection: $cutoffDate, displayedComponents: .date)
                        .labelsHidden()
                }
                if showsMarkAchievedToggle {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    HStack {
                        Text("标记本期已达标")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.ink)
                        Spacer()
                        Toggle("标记本期已达标", isOn: $markAchieved)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                if showsAutoSpendToggle {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(
                            "从消费推送自动累加",
                            isOn: Binding(
                                get: { autoSpendEnabled },
                                set: { next in
                                    autoSpendEnabled = next
                                    guard hadExistingTiers else { return }
                                    do {
                                        try store.setAutoSpendProgressEnabled(offerId: offerId, enabled: next)
                                        errorMessage = nil
                                        if let refreshed = store.trackedCampaign(offerId: offerId)?.headlineProgress?.value {
                                            if refreshed.unit == .cny || refreshed.unit == .usd || refreshed.unit == .hkd {
                                                amountText = Self.plainDecimalString(minorUnits: refreshed.minorUnits)
                                            } else if refreshed.unit == .count {
                                                countValue = max(0, Int((Double(refreshed.minorUnits) / 100.0).rounded()))
                                            }
                                        }
                                    } catch {
                                        autoSpendEnabled = !next
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            )
                        )
                        .font(DRFont.footnote)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        Text(autoSpendHint)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("保存进度") {
                    saveProgress()
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 410)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
        .onChange(of: amountText) { _, _ in errorMessage = nil }
        .onChange(of: targetAmountText) { _, _ in errorMessage = nil }
        .onChange(of: targetCountText) { _, _ in errorMessage = nil }
        .onChange(of: unitMode) { _, _ in errorMessage = nil }
    }

    private var autoSpendHint: String {
        if let row = store.trackedCampaign(offerId: offerId),
           row.offer.planningRules?.autoSpendRequiresPrimaryCard == true,
           let card = store.holdings.first(where: { $0.id == row.currentParticipation.subjectHoldingId }) {
            switch card.holdingMetadata.isPrimaryCard {
            case nil: return "限主卡，可在卡片资料确认；不明确的交易不计入"
            case false: return "仅限主卡，附属卡不自动累计"
            case true: break
            }
        }
        return "仅预估符合条件的消费和退款，可手动校准"
    }

    private func addMonetaryIncrement(_ delta: Double) {
        let base = parsedAmount ?? 0
        let updated = base + delta
        let minor = Int64((updated * 100).rounded())
        amountText = Self.plainDecimalString(minorUnits: minor)
        errorMessage = nil
    }

    private func saveProgress() {
        if hasInvalidTargetInput {
            errorMessage = "请输入大于 0 的达标目标，或留空不设门槛。"
            return
        }

        let civil = CalendarPlanner.civilDate(of: cutoffDate, in: .current)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTarget = canEditTarget ? parsedTargetQuantity : initialTargetQuantity
        let targetChanged = canEditTarget && newTarget != initialTargetQuantity
        let autoSettingChanged = showsAutoSpendToggle && !hadExistingTiers && autoSpendEnabled != initialAutoSpendEnabled

        let shouldMarkAchieved = effectiveTargetQuantity == nil && markAchieved
        let clearManual = initialMarkAchieved && !shouldMarkAchieved
        let progressInputUnchanged = trimmed.isEmpty
            && shouldMarkAchieved == initialMarkAchieved
            && currentEnteredQuantity == initialProgressQuantity
        let targetOnlyEdit = (targetChanged || autoSettingChanged)
            && progressInputUnchanged
            && (hadHeadlineProgress || (unitMode == .monetary && amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

        do {
            if targetChanged || autoSettingChanged {
                try store.setManualSpendTarget(
                    offerId: offerId,
                    target: newTarget,
                    autoTrackSpendProgress: showsAutoSpendToggle ? autoSpendEnabled : nil,
                    showToastMessage: targetOnlyEdit
                )
            }

            if targetOnlyEdit {
                store.scheduleNotificationReconcile()
                dismiss()
                return
            }

            let qty: ScaledQuantity?
            let finalLabel: String
            switch unitMode {
            case .monetary:
                if let amount = parsedAmount {
                    let parsedQty = ScaledQuantity(minorUnits: Int64((amount * 100).rounded()), unit: currencyUnit)
                    qty = parsedQty
                    finalLabel = trimmed.isEmpty
                        ? (shouldMarkAchieved ? "已达标 · \(formattedGroupedQuantity(parsedQty))" : "已累计 \(formattedGroupedQuantity(parsedQty))")
                        : trimmed
                } else if shouldMarkAchieved {
                    qty = nil
                    finalLabel = trimmed.isEmpty ? "已达标" : trimmed
                } else {
                    errorMessage = "请输入有效的累计金额。"
                    return
                }
            case .count:
                let countQty = ScaledQuantity(minorUnits: Int64(countValue) * 100, unit: .count)
                qty = countQty
                finalLabel = trimmed.isEmpty
                    ? (shouldMarkAchieved ? "已达标 · \(countValue) 笔" : "已记 \(countValue) 笔")
                    : trimmed
            }

            try store.recordProgress(
                offerId: offerId,
                label: finalLabel,
                value: qty,
                cutoffDate: civil,
                progressKind: shouldMarkAchieved ? .achieved : .total,
                clearManualAchievements: clearManual,
                editingParticipationID: editingParticipationID
            )
            store.scheduleNotificationReconcile()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

public struct TrackingReminderSheet: View {
    let store: WorkspaceStore
    let offerId: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showPersonalPicker: Bool
    @State private var personalFireDate: Date
    @State private var personalLabel: String = ""
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, offerId: String) {
        let detail = store.offerDetail(offerId: offerId)
        self.init(store: store, offerId: offerId, personalFireDate: Date().addingTimeInterval(7200),
                  showsPersonalPicker: detail?.reminderLevel == .off || detail?.personalReminders.isEmpty == false)
    }

    init(store: WorkspaceStore, offerId: String, personalFireDate: Date, showsPersonalPicker: Bool) {
        self.store = store
        self.offerId = offerId
        _showPersonalPicker = State(initialValue: showsPersonalPicker)
        _personalFireDate = State(initialValue: personalFireDate)
    }

    public var body: some View {
        let detail = store.offerDetail(offerId: offerId)
        let personalReminders = detail?.personalReminders ?? []

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("提醒设置")
                    .font(DRFont.sheetTitle)
                    .foregroundStyle(DRColor.ink)

                if let detail {
                    Text("\(IssuerRegistry.canonicalName(for: detail.offer.issuer)) · \(detail.offer.title)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if detail.fitStatus == .pending {
                            HStack(spacing: 8) {
                                Image(systemName: "questionmark.circle.fill")
                                    .foregroundStyle(DRColor.gold)
                                Text("当前资格为「待定」，参与前请核实适用条件。")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.gold)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        if detail.offer.deadline != nil || detail.offer.planningRules?.enrollmentDeadline != nil
                            || detail.offer.planningRules?.additionalEnrollmentDeadlines?.isEmpty == false
                            || detail.offer.planningRules?.dropSchedule != nil {
                            let ruleTiming = ruleReminderDescription(for: detail.offer)
                            VStack(alignment: .leading, spacing: 6) {
                                let allowsMustGrab = detail.fitStatus == .eligible && detail.offer.planningRules?.dropSchedule != nil
                                if allowsMustGrab {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("规则提醒")
                                            .font(DRFont.calloutStrong)
                                            .foregroundStyle(DRColor.ink)
                                        Text(ruleTiming)
                                            .font(DRFont.caption)
                                            .foregroundStyle(DRColor.dim)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    CompactCapsuleSegmentedControl(
                                        accessibilityLabel: "规则提醒",
                                        options: [ReminderLevel.off, .normal, .mustGrab],
                                        selection: Binding(
                                            get: { detail.reminderLevel },
                                            set: { level in updateReminder { try store.setReminderLevel(offerId: offerId, level: level) } }
                                        )
                                    ) { level in
                                        switch level {
                                        case .off: "关"
                                        case .normal: "开"
                                        case .mustGrab: "必抢"
                                        }
                                    }
                                } else {
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("规则提醒")
                                                .font(DRFont.calloutStrong)
                                                .foregroundStyle(DRColor.ink)
                                            Text(ruleTiming)
                                                .font(DRFont.caption)
                                                .foregroundStyle(DRColor.dim)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer(minLength: 8)
                                        Toggle("规则提醒", isOn: Binding(
                                            get: { detail.reminderLevel != .off },
                                            set: { on in updateReminder { try store.setReminderLevel(offerId: offerId, level: on ? .normal : .off) } }
                                        ))
                                        .labelsHidden()
                                        .toggleStyle(.drGreenSwitch)
                                        .accessibilityLabel("规则提醒")
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                    showPersonalPicker.toggle()
                                }
                            } label: {
                                HStack {
                                    Text("个人提醒（\(personalReminders.count)）")
                                        .font(DRFont.calloutStrong)
                                        .foregroundStyle(DRColor.ink)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(DRFont.captionStrong)
                                        .foregroundStyle(DRColor.dim)
                                        .rotationEffect(.degrees(showPersonalPicker ? 90 : 0))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showPersonalPicker {
                                if !personalReminders.isEmpty {
                                    VStack(spacing: 8) {
                                        ForEach(personalReminders, id: \.id) { pr in
                                            HStack(spacing: 10) {
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(pr.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? pr.label! : "个人提醒")
                                                        .font(DRFont.calloutStrong)
                                                        .foregroundStyle(pr.isActive ? DRColor.ink : DRColor.dim)
                                                    Text(formatPersonalReminderTimeOnly(pr))
                                                        .font(DRFont.caption)
                                                        .foregroundStyle(DRColor.dim)
                                                        .monospacedDigit()
                                                }
                                                Spacer()
                                                Toggle("", isOn: Binding(
                                                    get: { pr.isActive },
                                                    set: { enabled in
                                                        updateReminder { try store.togglePersonalReminder(offerId: offerId, id: pr.id, enabled: enabled) }
                                                    }
                                                ))
                                                .labelsHidden()
                                                .toggleStyle(.drGreenSwitch)
                                                Button(role: .destructive) {
                                                    updateReminder { try store.deletePersonalReminder(offerId: offerId, id: pr.id) }
                                                } label: {
                                                    Image(systemName: "trash")
                                                        .font(DRFont.footnote)
                                                        .foregroundStyle(DRColor.danger)
                                                }
                                                .buttonStyle(.borderless)
                                            }
                                        }
                                    }
                                    Rectangle().fill(DRColor.line).frame(height: 1)
                                }

                                DatePicker("提醒时间", selection: $personalFireDate, displayedComponents: [.date, .hourAndMinute])
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("备注")
                                        .font(DRFont.footnote)
                                        .foregroundStyle(DRColor.dim)
                                    TextField("备注", text: $personalLabel, prompt: Text("选填，如「记得领券」"))
                                        .labelsHidden()
                                        .textFieldStyle(.roundedBorder)
                                }

                                Button("添加个人提醒") {
                                    updateReminder {
                                        try store.savePersonalReminder(offerId: offerId, fireAt: personalFireDate, label: personalLabel)
                                        personalLabel = ""
                                    }
                                }
                                .buttonStyle(.drCompactNeutral)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(width: 450)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }

    private func updateReminder(_ update: () throws -> Void) {
        do {
            try update()
            store.scheduleNotificationReconcile()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
