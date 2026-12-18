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

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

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

                Text(rowSubtitleLine)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
                    .monospacedDigit()

                if let ratio {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DRColor.line)
                                .frame(height: 4)
                            Capsule()
                                .fill(DRColor.solid)
                                .frame(width: max(4, geo.size.width * ratio), height: 4)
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
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            if contrast == .increased && isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.accent.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect?()
        }
        .onHover { isHovered = $0 }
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
                if let onOpenReminder, !row.isStopped {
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
        if awards.contains(where: { $0.state == .claimable }) || row.phases.contains(.claimable) {
            return ("待领取", .warning)
        }
        if awards.contains(where: { $0.state == .promised }) || row.phases.contains(.promised) {
            return ("待发放", .warning)
        }
        if row.headlineProgress?.isAchieved == true { return ("已达标", .positive) }
        return ("进行中", .accent)
    }

    private var rowSubtitleLine: String {
        let issuer = IssuerRegistry.canonicalName(for: row.offer.issuer)
        if let progress = row.headlineProgress {
            let cleaned = progress.label
                .replacingOccurrences(of: "手动记录 · ", with: "")
                .replacingOccurrences(of: "官方进度 · ", with: "")
            let cutoff = progress.cutoffDate.map { " · 截至 \($0.month)/\($0.day)" } ?? ""
            return "\(issuer) · \(cleaned)\(cutoff)"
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
        if let value = progress.value,
           let firstTier = row.offer.planningRules?.tiers?.first,
           firstTier.threshold.minorUnits > 0 {
            return min(1.0, max(0.0, Double(value.minorUnits) / Double(firstTier.threshold.minorUnits)))
        }
        // Parse explicit `X / Y` progress ratios (e.g. "已完成 2 / 5 笔")
        if let regex = try? NSRegularExpression(pattern: "(\\d+(?:\\.\\d+)?)\\s*/\\s*(\\d+(?:\\.\\d+)?)") {
            let ns = progress.label as NSString
            if let match = regex.firstMatch(in: progress.label, range: NSRange(location: 0, length: ns.length)),
               let num = Double(ns.substring(with: match.range(at: 1))),
               let den = Double(ns.substring(with: match.range(at: 2))),
               den > 0 {
                return min(1.0, max(0.0, num / den))
            }
        }
        return nil
    }

    private func rowMilestoneLine(awards: [EntitlementRecord]) -> (text: String, isUrgent: Bool) {
        if row.isStopped { return ("已停止后续跟踪", false) }
        if let occ = row.openOccurrence, occ.canConfirmNow {
            let label = occ.deadlineLabel.isEmpty ? "待确认报名" : "\(formatTrackingShortDate(occ.deadlineLabel)) 报名截止"
            return (label, true)
        }
        if awards.contains(where: { $0.state == .claimable }) {
            return ("奖励已达标 · 待领取", true)
        }
        if awards.contains(where: { $0.state == .promised }) {
            return ("预计发放中 · 仅供参考", false)
        }
        if let deadline = row.offer.deadline, !deadline.isEmpty {
            return ("\(formatTrackingShortDate(deadline)) 截止", false)
        }
        return (row.listStatus(fitStatus: fitStatus, currentAwards: awards), false)
    }

    @ViewBuilder
    private func priorPeriodPill(_ prior: PriorPeriodInlineNote) -> some View {
        let shortText: String = {
            let monthPrefix = prior.periodKey.split(separator: "-").last.flatMap { Int($0) }.map { "\($0)月 " } ?? ""
            let shortStatus = prior.statusText.components(separatedBy: " · ").first ?? prior.statusText
            return "\(monthPrefix)\(shortStatus)"
        }()
        let pill = Text(shortText)
            .font(DRFont.captionStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
        store?.offerDetail(offerId: row.id)?.fitStatus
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
        if headlineProgress?.isAchieved == true { return "已达标" }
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
        !isStopped && offer.category == .taskCampaign && !phases.contains(.claimable)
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
            .padding(.horizontal, 12)
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func phaseFilterPill(phase: TrackingPhaseFilter, count: Int, isOn: Bool) -> some View {
        let btn = Button {
            if isOn {
                store.selectedTrackingPhases.remove(phase)
            } else {
                store.selectedTrackingPhases.insert(phase)
            }
        } label: {
            HStack(spacing: 3) {
                Text(phase.title)
                Text("\(count)")
                    .opacity(0.75)
                    .monospacedDigit()
            }
            .fixedSize()
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityAddTraits(isOn ? .isSelected : [])

        if isOn {
            btn.buttonStyle(.borderedProminent)
        } else {
            btn.buttonStyle(.bordered)
        }
    }
}

/// Interactive multi-month Tracking Calendar matching `TrackingCalendar.dc.html` & `TrackingDark.dc.html`.
public struct TrackingCalendarView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let weekdayHeaders = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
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
                    ControlGroup {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: -1)
                                focusSelectedDay()
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("上个月")
                        .help("上个月")

                        Button("今天") {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.jumpCalendarToToday()
                                focusSelectedDay()
                            }
                        }

                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: 1)
                                focusSelectedDay()
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .accessibilityLabel("下个月")
                        .help("下个月")
                    }
                    .controlSize(.small)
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

            // Weekday header left-aligned with date numbers
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .padding(.leading, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // Calendar Grid filling available vertical height cleanly
            GeometryReader { geo in
                let rowCount = max(1, monthDays.count / 7)
                let spacing: CGFloat = 4
                let cellHeight = max(84, floor((geo.size.height - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount)))

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: 7), spacing: spacing) {
                    ForEach(monthDays) { cell in
                        let date = cell.date
                        let dayEvents = cell.isCurrentMonth ? (eventsByDay[date] ?? []) : []
                        let isSelected = cell.isCurrentMonth && date == store.selectedCalendarDay
                        let isToday = date == store.referenceDate
                        let isPast = date < store.referenceDate

                        Button {
                            if cell.isCurrentMonth {
                                store.selectedCalendarDay = date
                                if let first = dayEvents.first {
                                    focusCalendarEvent(first)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("\(date.day)")
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(
                                            isToday ? Color.white
                                                : (!cell.isCurrentMonth || isPast ? DRColor.dim : DRColor.ink)
                                        )
                                        .monospacedDigit()
                                        .frame(minWidth: 22, minHeight: 22)
                                        .background(isToday ? DRColor.solid : .clear, in: Circle())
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
                            .padding(6)
                            .frame(maxWidth: .infinity, minHeight: cellHeight, maxHeight: cellHeight, alignment: .topLeading)
                            .background(
                                !cell.isCurrentMonth
                                    ? DRColor.hover.opacity(0.45)
                                    : (isSelected ? DRColor.tint : DRColor.page),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .opacity(cell.isCurrentMonth ? 1 : 0.65)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(DRColor.accent, lineWidth: 1.5)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!cell.isCurrentMonth)
                        .accessibilityLabel("\(date.month) 月 \(date.day) 日\(isToday ? " · 今天" : "")")
                        .accessibilityValue(dayEvents.map(shortCalendarLabel).joined(separator: "、"))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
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
        return Text(shortCalendarLabel(ev))
            .font(DRFont.captionStrong)
            .foregroundStyle(style.fg)
            .lineLimit(1)
            .padding(.horizontal, 5)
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
            return (DRColor.dim, .clear, true)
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
        case .overduePayoutCheck, .walletExpiry, .airlineValidity:
            return (DRColor.gold, DRColor.sand, false)
        default:
            return (DRColor.accent, DRColor.tint, false)
        }
    }

    private func shortCalendarLabel(_ ev: CalendarEvent) -> String {
        if ev.isInformational { return "预计发放" }
        switch ev.identity {
        case .trackedOccurrence(let occ):
            switch occ.kind {
            case .personalReminder: return "个人提醒"
            case .timedDrop: return "开抢场次"
            case .enrollmentWindow: return "报名截止"
            case .campaignDeadline: return "达标截止"
            }
        case .overduePayoutCheck:
            return "未发复查"
        default:
            return ev.subtitle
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
        case .walletExpiry(let id), .overduePayoutCheck(let id), .estimatedPayout(let id):
            if let entitlement = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement,
               let offerID = entitlement.linkedOfferId, store.trackedCampaign(offerId: offerID) != nil {
                store.selectTrackingDetail(offerID, periodKey: entitlement.periodKey)
            }
        case .airlineValidity, .pendingFactConfirmation, .activeProgress:
            break
        }
    }

    private func buildMonthCells(year: Int, month: Int) -> [CalendarCellDate] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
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
            }
            .scrollEdgeEffectStyle(.soft, for: .top)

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
                                Circle()
                                    .fill(item.dotColor)
                                    .frame(width: 6, height: 6)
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
            if case .trackedOccurrence(let occ) = ev.identity {
                return occ.kind == .enrollmentWindow || occ.kind == .timedDrop
            }
            return false
        }()

        let cardBody = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let issuer = ev.issuer {
                    IssuerMarkView(issuer: issuer, size: 30, cornerRadius: 8)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ev.title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text("\(ev.subtitle)\(ev.issuer.map { " · \($0)" } ?? "")")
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
                    SemanticTag("待报名", tone: .warning)
                }
            }

            if case .trackedOccurrence(let occ) = ev.identity,
               let row = store.trackedCampaign(offerId: occ.offerID) {
                if let open = row.openOccurrence, open.identity == occ, open.canConfirmNow {
                    HStack(spacing: 8) {
                        Button("记录已报名") {
                            do {
                                _ = try store.confirmOpenOccurrence(identity: occ)
                                store.scheduleNotificationReconcile()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .buttonStyle(.drCompactPrimary)

                        if let entry = row.offer.entries.first {
                            Button("复制报名链接") {
                                copyTextToPasteboard(entry.value)
                                store.showToast("已复制链接")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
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
                }

                Button {
                    onOpenReminder(occ.offerID)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bell")
                            .font(.system(size: 12, weight: .semibold))
                        Text(row.currentParticipation.reminderLevel == .off ? "开启截止提醒" : "管理提醒")
                    }
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                }
                .buttonStyle(.plain)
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

    private struct UpcomingDaySummary {
        let date: CivilDate
        let dotColor: Color
        let summary: String
    }

    private func upcomingMonthSummary(allEvents: [CalendarEvent], after selectedDay: CivilDate) -> [UpcomingDaySummary] {
        let future = allEvents.filter { $0.localDate > selectedDay }
        let grouped = Dictionary(grouping: future, by: \.localDate)
        return grouped.keys.sorted().map { date in
            let evs = grouped[date] ?? []
            let first = evs.first
            let color: Color = {
                guard let first else { return DRColor.accent }
                if case .trackedOccurrence(let occ) = first.identity {
                    switch occ.kind {
                    case .personalReminder: return DRColor.plum
                    case .timedDrop: return DRColor.accent
                    case .enrollmentWindow, .campaignDeadline: return DRColor.gold
                    }
                }
                return DRColor.gold
            }()
            let summary = evs.map(\.title).joined(separator: " · ")
            return UpcomingDaySummary(date: date, dotColor: color, summary: summary)
        }
    }

    private func formattedDayHeading(_ day: CivilDate) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        if let date = cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) {
            let wd = cal.component(.weekday, from: date)
            return "\(day.month)月\(day.day)日 \(weekdays[wd])"
        }
        return "\(day.month)月\(day.day)日"
    }

    private func relativeDaySuffix(_ day: CivilDate, today: CivilDate) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        guard let s = cal.date(from: DateComponents(year: today.year, month: today.month, day: today.day)),
              let e = cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
              let diff = cal.dateComponents([.day], from: s, to: e).day else {
            return ""
        }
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
    @Environment(\.isCompactDetail) private var isCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var errorMessage: String?
    @State private var showProgressSheet = false
    @State private var showReminderSheet = false
    @State private var showProgressLogs = false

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
                let slots = store.trackingSlots(for: row, periodKey: focusedPeriodKey, focus: focusedOccurrence)
                let slotPeriodKey = slots.first?.id.periodKey
                let focusID = focusedOccurrence.flatMap { focus in
                    slots.contains { $0.id == focus } ? focus.stableID : nil
                } ?? focusedPeriodKey

                ScrollViewReader { proxy in
                    detailScroll(row: row, slots: slots, slotPeriodKey: slotPeriodKey,
                                 currentPeriodKey: currentPeriodKey, progressLogs: progressLogs,
                                 fitStatus: fitStatus, award: award)
                    .onChange(of: focusID, initial: true) { _, target in
                        if let target { proxy.scrollTo(target) }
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
            }
        }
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
        currentPeriodKey: String, progressLogs: [ProgressSnapshot], fitStatus: FitStatus?, award: EntitlementRecord?
    ) -> some View {
        let activePersonal = row.currentParticipation.personalReminders.filter(\.isActive)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                RecordIdentityHeaderView(
                    issuer: IssuerRegistry.canonicalName(for: row.offer.issuer),
                    subtitle: "\(offerCategoryDisplay(row.offer.category)) · \(formatTrackingShortDate(row.currentParticipation.createdAt)) 开始跟踪",
                    onTapIssuer: {
                        store.openInstitution(IssuerRegistry.canonicalKey(for: row.offer.issuer))
                    }
                ) {
                    if row.isStopped {
                        SemanticTag("已停止", tone: .neutral)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(row.offer.title)
                        .font(DRFont.detailTitle)
                        .tracking(-0.3)
                        .foregroundStyle(DRColor.ink)

                    Text("\(row.offer.benefit)\(row.offer.cadence.map { " · \($0)" } ?? "")")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }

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
                    .id(slotPeriodKey == currentPeriodKey ? "current-progress-\(currentPeriodKey)" : currentPeriodKey)

                // Prior Cycle Outlined Card
                if let prior = row.priorPeriodNote {
                    priorPeriodOutlinedCard(prior, row: row)
                        .id(slotPeriodKey == prior.periodKey ? "prior-reward-\(prior.periodKey)" : prior.periodKey)
                }

                // Current Period Schedule / Slots
                if !slots.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本期安排")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .id(slotPeriodKey ?? "slots")

                        VStack(spacing: 0) {
                            ForEach(Array(slots.enumerated()), id: \.element.id.stableID) { idx, slot in
                                scheduleSlotRow(slot, row: row)
                                    .id(slot.id.stableID)
                                if idx < slots.count - 1 {
                                    Rectangle().fill(DRColor.line).frame(height: 1)
                                }
                            }
                        }
                        .drElevatedCard(cornerRadius: 14)
                    }
                }

                // Inline Reminders Card matching Tracking.dc.html
                if !row.isStopped {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("提醒")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)

                        VStack(spacing: 0) {
                            HStack {
                                Text("规则提醒 · 截止前 1 天、1 小时")
                                    .font(DRFont.body)
                                    .foregroundStyle(DRColor.ink)
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { row.currentParticipation.reminderLevel != .off },
                                    set: { on in
                                        writeSlot {
                                            try store.setReminderLevel(offerId: row.offer.id, level: on ? .normal : .off)
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            Rectangle().fill(DRColor.line).frame(height: 1)

                            HStack {
                                let personalSummary: String = {
                                    if let first = activePersonal.first {
                                        return "个人提醒 · \(first.label ?? String(first.fireAt.prefix(16)))"
                                    }
                                    return "个人提醒 · 未设置"
                                }()
                                Text(personalSummary)
                                    .font(DRFont.body)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Button(activePersonal.isEmpty ? "添加" : "管理") {
                                    showReminderSheet = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                        .drElevatedCard(cornerRadius: 14)
                    }
                }

                if showProgressLogs && !progressLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("进度依据（\(progressLogs.count)）")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                        VStack(spacing: 0) {
                            ForEach(Array(progressLogs.reversed().enumerated()), id: \.element.id) { idx, snap in
                                HStack {
                                    Text(snap.label)
                                        .font(DRFont.body)
                                        .foregroundStyle(DRColor.ink)
                                    Spacer()
                                    Text(snap.origin == .official ? "官方" : "手动记录")
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                    if let cutoff = snap.cutoffDate {
                                        Text(cutoff.isoString)
                                            .font(DRFont.footnote)
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                if idx < progressLogs.count - 1 {
                                    Rectangle().fill(DRColor.line).frame(height: 1)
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
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
    }

    private func currentPeriodCard(
        row: TrackedCampaignRow, fitStatus: FitStatus?, award: EntitlementRecord?, progressLogs: [ProgressSnapshot]
    ) -> some View {
        let status = periodStatus(for: row, fitStatus: fitStatus)
        let tiers = row.offer.planningRules?.tiers ?? []

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("本期 · \(formatTrackingPeriodLabel(row.periodLabel))")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                SemanticTag(status.title, tone: status.tone)
                Spacer()
            }

            if let progress = row.headlineProgress {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(progress.value.map { formattedGroupedQuantity($0) } ?? progress.label)
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()

                    if let firstTier = tiers.first {
                        Text("/ \(formattedGroupedQuantity(firstTier.threshold)) 第一档")
                            .font(.system(size: 14))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    let originText = progress.origin == .official ? "官方进度" : "手动记录"
                    let cutoffText = progress.cutoffDate.map { "截至 \($0.month)月\($0.day)日 · " } ?? ""
                    Text("\(cutoffText)\(originText)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }

                if !tiers.isEmpty, let currentVal = progress.value {
                    tieredProgressBar(current: currentVal, tiers: tiers)
                }
            } else {
                Text(row.offer.path ?? row.statusText)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
            }

            linkedAwards(for: row, periodKey: row.currentParticipation.periodKey)

            if !row.isStopped {
                HStack(spacing: 8) {
                    if row.canRecordProgress {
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
                    Capsule()
                        .fill(DRColor.solid)
                        .frame(width: max(6, geo.size.width * fillFraction), height: 8)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: fillFraction)

                    ForEach(Array(sorted.enumerated()), id: \.offset) { _, tier in
                        let pos = min(1.0, max(0.0, Double(tier.threshold.minorUnits) / Double(maxThreshold)))
                        Rectangle()
                            .fill(DRColor.dim)
                            .frame(width: 2, height: 14)
                            .offset(x: max(0, geo.size.width * pos - 1))
                    }
                }
            }
            .frame(height: 14)

            HStack {
                ForEach(Array(sorted.enumerated()), id: \.offset) { idx, tier in
                    if idx > 0 { Spacer(minLength: 4) }
                    Text("\(formattedGroupedQuantity(tier.threshold)) · 得 \(tier.reward)")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
        }
    }

    private func priorPeriodOutlinedCard(_ prior: PriorPeriodInlineNote, row: TrackedCampaignRow) -> some View {
        let awards = store.linkedEntitlements(offerId: row.id, periodKey: prior.periodKey)
        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(prior.label)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    SemanticTag("待发放", tone: .warning)
                }
                Text(prior.statusText)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
            Spacer(minLength: 8)
            if let firstAward = awards.first {
                Button("确认已到账") {
                    store.openEntitlement(id: firstAward.id, fromTitle: "跟踪")
                }
                .buttonStyle(.drCompactNeutral)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drOutlinedCard(cornerRadius: 16)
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
            HStack(spacing: 12) {
                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DRColor.good)
                        .frame(width: 20, height: 20)
                        .background(DRColor.mint, in: Circle())
                } else {
                    Circle()
                        .strokeBorder(slot.state == .pending ? DRColor.accent : DRColor.dim, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                }

                Text("\(slotDate.month)月\(slotDate.day)日")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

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

            if slot.state == .pending || slot.state == .needsVerification || slot.canSkip || slot.canRestore {
                let actions = Group {
                    if slot.state == .pending && isEnrollment {
                        entry(for: row, prominent: false)
                        Button("我已报名") { writeSlot { _ = try store.confirmOpenOccurrence(identity: slot.id) } }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if slot.state == .needsVerification || slot.state == .ineligible {
                        Button(slot.occurrence.requiresEnrollmentVerification ? "核对报名方式" : "核对资格") {
                            openOriginalOffer(row.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    if slot.canSkip {
                        Button("跳过本场") { writeSlot { try store.skipOccurrence(identity: slot.id) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if slot.canRestore {
                        Button("恢复本场") { writeSlot { try store.restoreSkippedOccurrence(identity: slot.id) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }
                    VStack(alignment: .leading, spacing: 6) { actions }
                }
                .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .opacity(slot.state == .skipped ? 0.72 : 1.0)
        .background(focusedOccurrence == slot.id && slot.state != .skipped ? DRColor.tint : .clear)
        .accessibilityIdentifier("tracking.slot.\(slot.id.stableID)")
    }

    private func slotTiming(_ occurrence: TrackedOccurrence, offer: OfferRecord) -> String {
        let kind = occurrence.identity.kind == .enrollmentWindow ? "报名截止" : "开抢时间"
        guard let time = occurrence.exactTime else { return kind }
        let zone = TimeZone(identifier: occurrence.governingTimeZoneID) ?? CalendarPlanner.governingTimeZone(for: offer)
        let format = Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                             locale: Locale(identifier: "zh_CN"), timeZone: zone, calendar: Calendar(identifier: .gregorian))
        return "\(kind) · \(time.formatted(format))"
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
        if let occurrence = row.openOccurrence {
            switch occurrence.enrollmentState {
            case .enrolled: return ("已报名", .positive)
            case .skipped: return ("已跳过", .neutral)
            case .notEnrolled:
                if fitStatus == .ineligible { return ("不适用", .neutral) }
                return (fitStatus == .pending ? "待核对" : "待报名", .warning)
            }
        }
        if row.phases.contains(.claimable) { return ("待领取", .warning) }
        if row.phases.contains(.inProgress) { return ("进行中", .accent) }
        if row.phases.contains(.promised) { return ("待发放", .warning) }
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

private func formatTrackingPeriodLabel(_ raw: String) -> String {
    let parts = raw.split(separator: "-")
    if parts.count == 2, let m = Int(parts[1]) {
        return "\(m)月"
    }
    return raw
}

// MARK: - Tracking Sheets (Opaque Surfaces)

public struct ManualProgressEditorSheet: View {
    let store: WorkspaceStore
    let offerId: String
    let offerTitle: String
    @Environment(\.dismiss) private var dismiss

    @State private var countValue: Int = 1
    @State private var label = ""
    @State private var cutoffDate: Date
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, offerId: String, offerTitle: String) {
        self.init(store: store, offerId: offerId, offerTitle: offerTitle, cutoffDate: Date())
    }

    init(store: WorkspaceStore, offerId: String, offerTitle: String, cutoffDate: Date) {
        self.store = store
        self.offerId = offerId
        self.offerTitle = offerTitle
        _cutoffDate = State(initialValue: cutoffDate)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记录当期进度")
                .font(DRFont.sheetTitle)

            Text(offerTitle)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            HStack {
                Text("当前累计")
                    .font(DRFont.calloutStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Stepper(value: $countValue, in: 0...999) {
                    Text("\(countValue) 笔")
                        .font(DRFont.metric)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                }
            }
            .padding(14)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                TextField("补充说明", text: $label, prompt: Text("选填，留空自动记为「已记 \(countValue) 笔」"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                DatePicker("截至日期", selection: $cutoffDate, displayedComponents: .date)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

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
                    let civil = CalendarPlanner.civilDate(of: cutoffDate, in: .current)
                    let qty = ScaledQuantity(double: Double(countValue), unit: .count)
                    let finalLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "已记 \(countValue) 笔"
                        : label.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        try store.recordProgress(offerId: offerId, label: finalLabel, value: qty, cutoffDate: civil)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
        .frame(width: 410)
    }
}

public struct TrackingReminderSheet: View {
    let store: WorkspaceStore
    let offerId: String
    @Environment(\.dismiss) private var dismiss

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
        let activeReminders = detail?.personalReminders ?? []

        VStack(alignment: .leading, spacing: 14) {
            Text("提醒设置")
                .font(DRFont.sheetTitle)

            if let detail {
                Text("\(detail.offer.issuer) · \(detail.offer.title)")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)

                if detail.fitStatus == .pending {
                    HStack(spacing: 8) {
                        Image(systemName: "questionmark.circle.fill")
                            .foregroundStyle(DRColor.gold)
                        Text("当前资格为「待定」，参与前请核实适用条件。")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.gold)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if detail.offer.deadline != nil || detail.offer.planningRules?.enrollmentDeadline != nil
                    || detail.offer.planningRules?.additionalEnrollmentDeadlines?.isEmpty == false
                    || detail.offer.planningRules?.dropSchedule != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        let allowsMustGrab = detail.fitStatus == .eligible && detail.offer.planningRules?.dropSchedule != nil
                        if allowsMustGrab {
                            Text("规则提醒")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Picker("规则提醒", selection: Binding(
                                get: { detail.reminderLevel },
                                set: { level in updateReminder { try store.setReminderLevel(offerId: offerId, level: level) } }
                            )) {
                                Text("关").tag(ReminderLevel.off)
                                Text("开").tag(ReminderLevel.normal)
                                Text("必抢").tag(ReminderLevel.mustGrab)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("规则提醒")
                        } else {
                            HStack {
                                Text("规则提醒")
                                    .font(DRFont.calloutStrong)
                                    .foregroundStyle(DRColor.ink)
                                Spacer()
                                Toggle("规则提醒", isOn: Binding(
                                    get: { detail.reminderLevel != .off },
                                    set: { on in updateReminder { try store.setReminderLevel(offerId: offerId, level: on ? .normal : .off) } }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityLabel("规则提醒")
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                EditorialDisclosure("个人提醒（\(activeReminders.count)）", isExpanded: $showPersonalPicker) {
                    ForEach(activeReminders, id: \.id) { pr in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { pr.isActive },
                                set: { enabled in
                                    updateReminder { try store.togglePersonalReminder(offerId: offerId, id: pr.id, enabled: enabled) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(pr.label ?? "个人提醒")
                                        .font(DRFont.calloutStrong)
                                    if let fireDate = ISO8601Timestamp.date(from: pr.fireAt) {
                                        Text(fireDate.formatted(date: .abbreviated, time: .shortened))
                                            .font(DRFont.caption)
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }
                                }
                            }
                            Spacer()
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
        .padding(22)
        .drOpaqueSheetSurface()
        .frame(width: 450)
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
