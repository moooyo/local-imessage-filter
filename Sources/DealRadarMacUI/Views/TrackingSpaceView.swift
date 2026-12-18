import DealRadarCore
import SwiftUI

/// Tracking rows share a fixed 76pt height; issuer keeps high layout priority so names never truncate to `招商...` (F11).
public struct TrackedCampaignRowView: View {
    let row: TrackedCampaignRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenReminder: (() -> Void)?
    let onOpenProgress: (() -> Void)?
    let onOpenPriorPeriod: (() -> Void)?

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
        HStack(alignment: .center, spacing: 10) {
            IssuerMarkView(issuer: row.offer.issuer, size: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(row.offer.title)
                    .font(DRFont.subheadlineStrong)
                    .foregroundStyle(row.isStopped ? DRColor.dim : DRColor.ink)
                    .lineLimit(1, reservesSpace: true)

                HStack(spacing: 4) {
                    Text(row.offer.issuer)
                        .lineLimit(1)
                        .layoutPriority(2)
                    if let period = periodCaption {
                        Text("· \(period)")
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    if let prior = row.priorPeriodNote, let onOpenPriorPeriod {
                        priorPeriodButton(prior, action: onOpenPriorPeriod)
                    }
                }
                .font(DRFont.caption)
                .foregroundStyle(DRColor.dim)
                .frame(height: 18)

                Text(row.listStatus(fitStatus: fitStatus, currentAwards: awards))
                    .accessibilityIdentifier("tracking.row.status")
                    .font(DRFont.footnote)
                    .foregroundStyle(row.isStopped ? DRColor.dim : DRColor.ink)
                    .lineLimit(1, reservesSpace: true)
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)

            quickActionButton
        }
        .padding(.horizontal, 14)
        .frame(height: 76)
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? DRColor.accent.opacity(0.24) : .clear, lineWidth: 1)
        )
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
                    Label("在发现中查看原活动", systemImage: "safari")
                }
                Button(role: row.isStopped ? nil : .destructive) {
                    _ = store.toggleTracking(offerId: row.offer.id)
                } label: {
                    Label(row.isStopped ? "恢复跟踪" : "停止跟踪", systemImage: row.isStopped ? "arrow.clockwise" : "xmark.circle")
                }
            }
        }
    }

    private func priorPeriodButton(_ prior: PriorPeriodInlineNote, action: @escaping () -> Void) -> some View {
        let caption = "\(prior.label) · \(prior.statusText)"
        return Button(action: action) {
            HStack(spacing: 2) {
                Text("上期未结")
                Image(systemName: "chevron.right")
                    .font(DRFont.micro.weight(.semibold))
            }
            .font(DRFont.micro.weight(.medium))
            .foregroundStyle(DRColor.plum)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(DRColor.lav, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(caption)
        .accessibilityLabel("查看上期未结奖励")
        .accessibilityHint(caption)
        .accessibilityIdentifier("tracking.prior-period")
    }

    private var periodCaption: String? {
        let period = row.periodLabel
        guard !period.isEmpty, period != row.statusText else { return nil }
        return period
    }

    @ViewBuilder
    private var quickActionButton: some View {
        if let store, let occ = row.openOccurrence, occ.canConfirmNow, fitStatus == .eligible {
            rowAction("我已报名") {
                writeOccurrence(store) { _ = try store.confirmOpenOccurrence(identity: occ.identity) }
            }
        } else if let store, let occ = row.openOccurrence, occ.canConfirmNow, fitStatus == .pending {
            rowAction("核对资格") {
                store.openOffer(id: row.id, fromTitle: "跟踪")
            }
        } else if let store, let award = row.claimableAward(in: store) {
            rowAction("去领取") {
                store.openEntitlement(id: award.id, fromTitle: "跟踪")
            }
        } else if let onOpenProgress, row.canRecordProgress {
            rowAction("记进度", action: onOpenProgress)
        }
    }

    private func rowAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(TrackingRowActionStyle(isRowSelected: isSelected))
            .fixedSize()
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

/// High-contrast row action pill readable in both Light and Dark selected states (D5A).
private struct TrackingRowActionStyle: ButtonStyle {
    let isRowSelected: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DRFont.captionStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 25)
            .background(isRowSelected ? DRColor.page : DRColor.tint, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(DRColor.accent.opacity(isRowSelected ? 0.36 : 0.16), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .overlay {
                Capsule()
                    .fill(DRColor.accent.opacity(isHovered ? 0.10 : 0))
                    .allowsHitTesting(false)
            }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// Header controls for Tracking (`列表 | 日历` + soft-fading horizontal phase filter bar, F11).
public struct TrackingHeaderControlsView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DRSegmentedControl(selection: $store.trackingDisplayMode,
                                   options: TrackingDisplayMode.allCases, title: \.title)
                    .fixedSize()
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("跟踪视图")

                Spacer()

                if store.trackingDisplayMode == .list {
                    Text("按加入时间")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chipButton("全部", isSelected: store.selectedTrackingPhases.isEmpty) {
                        store.selectedTrackingPhases.removeAll()
                    }
                    ForEach(TrackingPhaseFilter.allCases) { phase in
                        let isOn = store.selectedTrackingPhases.contains(phase)
                        chipButton(phase.title, isSelected: isOn) {
                            if isOn {
                                store.selectedTrackingPhases.remove(phase)
                            } else {
                                store.selectedTrackingPhases.insert(phase)
                            }
                        }
                    }
                }
                .padding(.trailing, 14)
            }
            .mask(
                HStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 18)
                }
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func chipButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DRFont.caption.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DRColor.accent : DRColor.dim)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(isSelected ? DRColor.tint : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Interactive multi-month Tracking Calendar with distinct Today circle vs Selected cell and aligned headers (F10).
public struct TrackingCalendarView: View {
    @Bindable var store: WorkspaceStore

    private let weekdayHeaders = ["一", "二", "三", "四", "五", "六", "日"]
    private let showsCompactCells: Bool

    public init(store: WorkspaceStore, showsCompactCells: Bool = false) {
        self.store = store
        self.showsCompactCells = showsCompactCells
    }

    public var body: some View {
        let events = store.calendarEvents()
        let eventsByDay = Dictionary(grouping: events, by: \.localDate)
        let monthDays = buildMonthCells(year: store.calendarYear, month: store.calendarMonth)
        let selectedEvents = eventsByDay[store.selectedCalendarDay] ?? []

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                CircularIconButton(systemImage: "chevron.left", help: "上个月", size: 26) {
                    store.shiftCalendarMonth(by: -1)
                    focusSelectedDay()
                }

                Text("\(String(store.calendarYear)) 年 \(store.calendarMonth) 月")
                    .font(DRFont.rowTitle)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(minWidth: 108)

                CircularIconButton(systemImage: "chevron.right", help: "下个月", size: 26) {
                    store.shiftCalendarMonth(by: 1)
                    focusSelectedDay()
                }

                Spacer()

                Button("今天") {
                    store.jumpCalendarToToday()
                    focusSelectedDay()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if !store.selectedTrackingPhases.isEmpty {
                let names = TrackingPhaseFilter.allCases.filter { store.selectedTrackingPhases.contains($0) }
                    .map(\.title).joined(separator: "、")
                HStack {
                    Text("已按「\(names)」筛选 · 本月 \(events.count) 项")
                        .font(DRFont.caption.weight(.medium))
                        .foregroundStyle(DRColor.accent)
                    Spacer()
                    Button("显示全部") {
                        store.selectedTrackingPhases.removeAll()
                    }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(DRColor.tint.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            // Weekday row aligned leading with day numbers (F10)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .padding(.leading, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 5)

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                    ForEach(Array(monthDays.enumerated()), id: \.offset) { _, maybeDate in
                        if let date = maybeDate {
                            let dayEvents = eventsByDay[date] ?? []
                            let isSelected = date == store.selectedCalendarDay
                            let isToday = date == store.referenceDate
                            let hasEvents = !dayEvents.isEmpty

                            Button {
                                store.selectedCalendarDay = date
                                if let first = dayEvents.first {
                                    focusCalendarEvent(first)
                                } else {
                                    store.selectedTrackedOfferId = nil
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        // F10: Solid circular indicator strictly for Today; decoupled from Selected cell ring.
                                        Text("\(date.day)")
                                            .font(DRFont.caption.weight(isToday || isSelected ? .bold : .medium))
                                            .foregroundStyle(isToday ? Color.white : (isSelected ? DRColor.accent : DRColor.ink))
                                            .monospacedDigit()
                                            .frame(width: 22, height: 22)
                                            .background(isToday ? DRColor.solid : .clear, in: Circle())
                                        Spacer()
                                    }

                                    if let first = dayEvents.first {
                                        HStack(spacing: 2) {
                                            if showsCompactCells {
                                                Image(systemName: "circle.fill").font(.system(size: 5))
                                                Text(dayEvents.count.formatted()).monospacedDigit()
                                            } else {
                                                Text(shortCalendarLabel(first))
                                                    .lineLimit(1)
                                                if dayEvents.count > 1 {
                                                    Text("+\(dayEvents.count - 1)")
                                                        .fixedSize()
                                                }
                                            }
                                        }
                                        .accessibilityHidden(true)
                                        .font(DRFont.micro)
                                        .foregroundStyle(dayEvents.allSatisfy(\.isInformational) ? DRColor.plum : DRColor.accent)
                                        .padding(.horizontal, 2)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(5)
                                .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
                                .background(
                                    isSelected ? DRColor.tint : (hasEvents ? DRColor.page : DRColor.hover.opacity(0.45)),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? DRColor.accent : (hasEvents ? DRColor.cardBorder : .clear),
                                            lineWidth: isSelected ? 1.5 : 0.75
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(date.month) 月 \(date.day) 日\(isToday ? " · 今天" : "")")
                            .accessibilityValue(dayEvents.map(shortCalendarLabel).joined(separator: "、"))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        } else {
                            Color.clear.frame(height: 62)
                        }
                    }
                }
                .padding(.horizontal, 14)

                // Selected day event agenda
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(store.selectedCalendarDay.month) 月 \(store.selectedCalendarDay.day) 日\(store.selectedCalendarDay == store.referenceDate ? " · 今天" : "")")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                        Spacer()
                    }
                    .padding(.top, 12)

                    if selectedEvents.isEmpty {
                        Text(store.selectedTrackingPhases.isEmpty ? "这天没有安排。" : "当前状态筛选下，这天没有安排。")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(selectedEvents, id: \.identity.stableID) { ev in
                            Button {
                                selectCalendarEvent(ev)
                            } label: {
                                HStack(spacing: 9) {
                                    if let issuer = ev.issuer {
                                        IssuerMarkView(issuer: issuer, size: 22)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ev.title)
                                            .font(DRFont.callout.weight(.medium))
                                            .foregroundStyle(DRColor.ink)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(ev.subtitle)
                                                .font(DRFont.caption)
                                                .foregroundStyle(ev.isInformational ? DRColor.plum : DRColor.dim)
                                            if ev.isInformational {
                                                SemanticTag("仅供参考", tone: .plum)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(DRFont.captionStrong)
                                        .foregroundStyle(DRColor.dim)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .drElevatedCard(cornerRadius: 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 28)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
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
        } else {
            store.selectedTrackedOfferId = nil
        }
    }

    @discardableResult
    private func focusCalendarEvent(_ event: CalendarEvent) -> Bool {
        switch event.identity {
        case .trackedOccurrence(let occurrence):
            store.selectTrackingDetail(occurrence.offerID, occurrence: occurrence)
            return true
        case .walletExpiry(let id), .overduePayoutCheck(let id), .estimatedPayout(let id):
            if let entitlement = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement,
               let offerID = entitlement.linkedOfferId, store.trackedCampaign(offerId: offerID) != nil {
                store.selectTrackingDetail(offerID, periodKey: entitlement.periodKey)
                return true
            }
        case .airlineValidity, .pendingFactConfirmation, .activeProgress:
            break
        }
        store.selectedTrackedOfferId = nil
        return false
    }

    private func selectCalendarEvent(_ event: CalendarEvent) {
        if !focusCalendarEvent(event) {
            switch event.identity {
            case .walletExpiry(let id), .overduePayoutCheck(let id), .estimatedPayout(let id):
                store.openEntitlement(id: id, fromTitle: "跟踪日历")
            case .airlineValidity(let validity):
                store.openEntitlement(id: validity.entitlementID, fromTitle: "跟踪日历")
            case .trackedOccurrence, .pendingFactConfirmation, .activeProgress:
                break
            }
        }
    }

    private func buildMonthCells(year: Int, month: Int) -> [CivilDate?] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        guard let firstOfMonth = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else {
            return []
        }
        let weekday = cal.component(.weekday, from: firstOfMonth)
        let leadingBlanks = (weekday + 5) % 7
        var cells: [CivilDate?] = Array(repeating: nil, count: leadingBlanks)
        for day in range {
            cells.append(CivilDate(year: year, month: month, day: day))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }
}

/// Editorial Tracking Detail view with floating Liquid Glass dock (D2A), deduplicated headings (F12), and elevated dark cards (D5A).
public struct TrackingDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    let focusedPeriodKey: String?
    let focusedOccurrence: OccurrenceIdentity?
    let onOpenOfferInDiscovery: ((String) -> Void)?
    @Environment(\.isCompactDetail) private var isCompact

    @State private var errorMessage: String?
    @State private var showProgressSheet = false
    @State private var showReminderSheet = false
    @State private var showProgressLogs = false

    public init(
        store: WorkspaceStore,
        offerId: String,
        focusedPeriodKey: String? = nil,
        focusedOccurrence: OccurrenceIdentity? = nil,
        onOpenOfferInDiscovery: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.offerId = offerId
        self.focusedPeriodKey = focusedPeriodKey
        self.focusedOccurrence = focusedOccurrence
        self.onOpenOfferInDiscovery = onOpenOfferInDiscovery
    }

    public var body: some View {
        let row = store.trackedCampaign(offerId: offerId)

        Group {
            if let row {
                let activePersonal = row.currentParticipation.personalReminders.filter(\.isActive)
                let remLabel = reminderSummaryText(level: row.currentParticipation.reminderLevel, personalCount: activePersonal.count)
                let award = row.claimableAward(in: store)
                let fitStatus = store.offerDetail(offerId: row.id)?.fitStatus
                let progressLogs = row.currentParticipation.logs.filter { $0.deletedAt == nil }
                let currentPeriodKey = row.currentParticipation.periodKey
                let slots = store.trackingSlots(for: row, periodKey: focusedPeriodKey, focus: focusedOccurrence)
                let slotPeriodKey = slots.first?.id.periodKey
                let focusID = focusedOccurrence.flatMap { focus in
                    slots.contains { $0.id == focus } ? focus.stableID : nil
                } ?? focusedPeriodKey

                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        detailScroll(row: row, slots: slots, slotPeriodKey: slotPeriodKey,
                                     currentPeriodKey: currentPeriodKey, progressLogs: progressLogs,
                                     fitStatus: fitStatus, award: award)
                        .onChange(of: focusID, initial: true) { _, target in
                            if let target { proxy.scrollTo(target) }
                        }
                    }

                    actionDock(row: row, award: award, reminderLabel: remLabel)
                }
                .background(DRColor.paper)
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
        let showsCurrentPeriodCard = slotPeriodKey != currentPeriodKey
            || row.headlineProgress != nil
            || !store.linkedEntitlements(offerId: row.id, periodKey: currentPeriodKey).isEmpty

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // F12: Show category subtitle instead of repeating row.offer.title right above the H1 title.
                RecordIdentityHeaderView(
                    issuer: row.offer.issuer,
                    subtitle: offerCategoryDisplay(row.offer.category),
                    onTapIssuer: {
                        store.openInstitution(IssuerRegistry.canonicalKey(for: row.offer.issuer))
                    }
                ) {
                    if row.isStopped {
                        SemanticTag("已停止", tone: .neutral)
                    } else {
                        CircularMenuButton(help: "跟踪操作") {
                            if let award {
                                Button("查看卡包记录") { store.openEntitlement(id: award.id, fromTitle: "跟踪") }
                            } else {
                                Button("设置提醒…") { showReminderSheet = true }
                            }
                            if row.canRecordProgress {
                                Button("记录当期进度…") { showProgressSheet = true }
                            }
                            Divider()
                            Button("停止后续跟踪", role: .destructive) {
                                _ = store.toggleTracking(offerId: row.offer.id)
                            }
                        }
                    }
                }

                Text(row.offer.title)
                    .font(DRFont.detailTitle)
                    .foregroundStyle(DRColor.ink)
                    .padding(.top, 18)

                Text("\(row.offer.benefit)\(row.offer.cadence.map { " · \($0)" } ?? "")")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                    .padding(.top, 4)

                if row.isStopped {
                    Text("已停止后续跟踪，已保留历史与未结奖励。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .drElevatedCard(cornerRadius: 12)
                        .padding(.top, 14)
                }

                if let prior = row.priorPeriodNote {
                    let isFocused = focusedPeriodKey == prior.periodKey && focusedOccurrence == nil
                    periodCard(
                        title: prior.label,
                        tagText: "上期未结",
                        tagTone: .plum,
                        isFocused: isFocused
                    ) {
                        Text(prior.statusText)
                            .font(DRFont.callout)
                            .foregroundStyle(DRColor.ink)
                        linkedAwards(for: row, periodKey: prior.periodKey)
                    }
                    .id(slotPeriodKey == prior.periodKey ? "prior-reward-\(prior.periodKey)" : prior.periodKey)
                    .padding(.top, 16)
                }

                if showsCurrentPeriodCard {
                    currentPeriodCard(row: row, fitStatus: fitStatus, award: award,
                                      hasSlots: slotPeriodKey == currentPeriodKey)
                        .id(slotPeriodKey == currentPeriodKey ? "current-progress-\(currentPeriodKey)" : currentPeriodKey)
                        .padding(.top, 16)
                }

                if let slotPeriodKey {
                    // F12: Avoid repeating `2026-12` directly below a `2026-12` summary card.
                    let slotSectionTitle = (slotPeriodKey == currentPeriodKey && showsCurrentPeriodCard)
                        ? "本期场次"
                        : (slotPeriodKey == currentPeriodKey ? row.periodLabel : slotPeriodKey)
                    Text(slotSectionTitle)
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .id(slotPeriodKey)
                        .padding(.top, 16)
                    ForEach(slots) { slot in
                        slotCard(slot, row: row)
                            .id(slot.id.stableID)
                            .padding(.top, 10)
                    }
                }

                if !progressLogs.isEmpty {
                    EditorialDisclosure("进度记录（\(progressLogs.count)）", isExpanded: $showProgressLogs) {
                        ForEach(progressLogs.reversed(), id: \.id) { snap in
                            HStack {
                                Text(snap.label)
                                    .font(DRFont.callout)
                                    .foregroundStyle(DRColor.ink)
                                Spacer()
                                if let cutoff = snap.cutoffDate {
                                    Text(cutoff.isoString)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, isCompact ? 16 : 30)
            .padding(.top, 20)
            .padding(.bottom, 28)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
    }

    private func actionDock(row: TrackedCampaignRow, award: EntitlementRecord?, reminderLabel: String) -> some View {
        ActionDockBar {
            Button("查看原活动") { openOriginalOffer(row.id) }
                .buttonStyle(.drSecondary)

            if row.isStopped {
                Button("恢复跟踪") { _ = store.toggleTracking(offerId: row.offer.id) }
                    .buttonStyle(.drPrimary)
            } else if let award {
                Button("查看权益") { store.openEntitlement(id: award.id, fromTitle: "跟踪") }
                    .buttonStyle(.drSecondary)
            } else {
                Button {
                    showReminderSheet = true
                } label: {
                    Label("提醒 · \(reminderLabel)", systemImage: "bell")
                }
                .buttonStyle(reminderLabel == "关" ? .drNeutral : .drPrimary)
            }
        }
    }

    private func currentPeriodCard(row: TrackedCampaignRow, fitStatus: FitStatus?, award: EntitlementRecord?,
                                   hasSlots: Bool) -> some View {
        let status = periodStatus(for: row, fitStatus: fitStatus)
        return periodCard(title: row.periodLabel, tagText: status.title, tagTone: status.tone,
                          isFocused: focusedPeriodKey == row.currentParticipation.periodKey && focusedOccurrence == nil && !hasSlots) {
            linkedAwards(for: row, periodKey: row.currentParticipation.periodKey)
            if let progress = row.headlineProgress {
                Text(progress.label)
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                if let cutoff = progress.cutoffDate {
                    Text("截至 \(cutoff.isoString)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                if row.canRecordProgress {
                    Button("记录进度") { showProgressSheet = true }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
            } else if !hasSlots {
                Text(row.offer.path ?? row.statusText)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                if !row.isStopped, award == nil, !row.phases.contains(.claimable), row.openOccurrence == nil {
                    DetailActionGroup {
                        entry(for: row, prominent: false)
                        if row.canRecordProgress {
                            Button("记录进度") { showProgressSheet = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func slotCard(_ slot: TrackingSlotDetail, row: TrackedCampaignRow) -> some View {
        let slotDate = slot.occurrence.localDate
        let isEnrollment = slot.id.kind == .enrollmentWindow
        let status: (String, SemanticTag.Tone) = switch slot.state {
        case .pending: (isEnrollment ? "待报名" : "待开抢", .warning)
        case .upcoming: ("尚未开放", .warning)
        case .needsVerification: ("待核对", .warning)
        case .enrolled: (isEnrollment ? "已报名" : "已确认", .positive)
        case .skipped: ("已跳过", .neutral)
        case .expired: (isEnrollment ? "已截止" : "已开抢", .neutral)
        case .stopped: ("已停止", .neutral)
        case .ineligible: ("不适用", .neutral)
        case .quotaReached: ("已达本期上限", .neutral)
        }
        return periodCard(title: "\(slotDate.month)/\(slotDate.day) · \(isEnrollment ? "报名" : "定时开抢")",
                          tagText: status.0, tagTone: status.1, isFocused: focusedOccurrence == slot.id) {
            Text(slotTiming(slot.occurrence, offer: row.offer))
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .monospacedDigit()
            DetailActionGroup {
                if slot.state == .pending && isEnrollment {
                    entry(for: row, prominent: true)
                    Button("我已报名") { writeSlot { _ = try store.confirmOpenOccurrence(identity: slot.id) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if slot.state == .needsVerification || slot.state == .ineligible {
                    Button(slot.occurrence.requiresEnrollmentVerification ? "核对报名方式" : "核对资格") {
                        openOriginalOffer(row.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if slot.canSkip {
                    Button("跳过本场") { writeSlot { try store.skipOccurrence(identity: slot.id) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if slot.canRestore {
                    Button("恢复本场") { writeSlot { try store.restoreSkippedOccurrence(identity: slot.id) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .accessibilityIdentifier("tracking.slot.\(slot.id.stableID)")
    }

    private func slotTiming(_ occurrence: TrackedOccurrence, offer: OfferRecord) -> String {
        let kind = occurrence.identity.kind == .enrollmentWindow ? "报名截止" : "开抢时间"
        guard let time = occurrence.exactTime else { return "\(kind) · \(occurrence.localDate.isoString)" }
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
        if row.phases.contains(.inProgress) { return ("进行中", .positive) }
        if row.phases.contains(.promised) { return ("待发放", .accent) }
        return (row.statusText, .neutral)
    }

    private func linkedAwards(for row: TrackedCampaignRow, periodKey: String) -> some View {
        ForEach(store.linkedEntitlements(offerId: row.id, periodKey: periodKey), id: \.id) { award in
            Button {
                store.openEntitlement(id: award.id, fromTitle: "跟踪")
            } label: {
                Label(award.title, systemImage: "wallet.bifold")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
    }

    private func periodCard<Content: View>(
        title: String,
        tagText: String,
        tagTone: SemanticTag.Tone,
        isFocused: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    periodTitle(title)
                    Spacer(minLength: 8)
                    SemanticTag(tagText, tone: tagTone)
                }
                VStack(alignment: .leading, spacing: 5) {
                    periodTitle(title)
                    SemanticTag(tagText, tone: tagTone)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drElevatedCard(cornerRadius: 14)
        // F12: Subtle leading accent indicator for explicit deep-link focus instead of loud full-card focus box.
        .overlay(alignment: .leading) {
            if isFocused {
                Capsule()
                    .fill(DRColor.accent)
                    .frame(width: 3)
                    .padding(.vertical, 12)
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
    }

    private func periodTitle(_ title: String) -> some View {
        Text(title)
            .font(DRFont.subheadlineStrong)
            .foregroundStyle(DRColor.ink)
    }

    private func reminderSummaryText(level: ReminderLevel, personalCount: Int) -> String {
        let base: String
        switch level {
        case .off: base = "关"
        case .normal: base = "开"
        case .mustGrab: base = "必抢"
        }
        if base != "关" && personalCount > 0 { return "\(base) + 个人" }
        if base != "关" { return base }
        if personalCount > 0 { return "个人" }
        return "关"
    }
}

// MARK: - Tracking Sheets (D4A, F13)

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

            HStack(spacing: 22) {
                Spacer()
                CircularIconButton(systemImage: "minus", help: "减少 1 笔", size: 38) {
                    countValue = max(0, countValue - 1)
                }

                Text("\(countValue) 笔")
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(minWidth: 72)

                CircularIconButton(systemImage: "plus", isActive: true, help: "增加 1 笔", size: 38) {
                    countValue += 1
                }
                Spacer()
            }
            .padding(.vertical, 6)

            VStack(alignment: .leading, spacing: 10) {
                TextField("补充说明", text: $label, prompt: Text("选填，留空自动记为「已记 \(countValue) 笔」"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                DatePicker("截至日期", selection: $cutoffDate, displayedComponents: .date)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 410)
    }
}

/// Additive reminder sheet with native Liquid Glass chrome, full-width warning banner (F13), and native Toggle/Segmented controls.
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
                        Text("当前资格为「待定」，开启提醒后请在参与前核实适用条件。")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.gold)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DRColor.gold.opacity(0.26), lineWidth: 0.75)
                    }
                }

                if detail.offer.deadline != nil || detail.offer.planningRules?.enrollmentDeadline != nil
                    || detail.offer.planningRules?.additionalEnrollmentDeadlines?.isEmpty == false
                    || detail.offer.planningRules?.dropSchedule != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        let allowsMustGrab = detail.fitStatus == .eligible && detail.offer.planningRules?.dropSchedule != nil
                        if allowsMustGrab {
                            Text("官方规则提醒")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            DRSegmentedControl(selection: Binding(
                                get: { detail.reminderLevel },
                                set: { level in updateReminder { try store.setReminderLevel(offerId: offerId, level: level) } }
                            ), options: [.off, .normal, .mustGrab], fillsWidth: true) { level in
                                switch level {
                                case .off: "关"
                                case .normal: "开"
                                case .mustGrab: "必抢"
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("官方规则提醒")
                        } else {
                            Toggle("开启官方规则提醒", isOn: Binding(
                                get: { detail.reminderLevel != .off },
                                set: { on in updateReminder { try store.setReminderLevel(offerId: offerId, level: on ? .normal : .off) } }
                            ))
                            .toggleStyle(.switch)
                            .font(DRFont.callout.weight(.medium))
                            .accessibilityLabel("官方规则提醒")
                        }

                        if detail.reminderLevel != .off {
                            Text(detail.reminderLevel == .mustGrab
                                 ? "开抢前 10 分钟 · 时间敏感通知，免打扰期间也会提醒"
                                 : "按官方日期或时间安排 · 遵循免打扰时段")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.accent)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DRColor.tint.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drElevatedCard(cornerRadius: 12)
                }

                EditorialDisclosure("个人提醒时间（独立叠加 · \(activeReminders.count)）", isExpanded: $showPersonalPicker) {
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
                                        .font(DRFont.callout.weight(.medium))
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
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.danger)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    DatePicker("提醒时间", selection: $personalFireDate, displayedComponents: [.date, .hourAndMinute])
                    TextField("备注", text: $personalLabel, prompt: Text("选填"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)

                    Button("添加个人提醒") {
                        updateReminder {
                            try store.savePersonalReminder(offerId: offerId, fireAt: personalFireDate, label: personalLabel)
                            personalLabel = ""
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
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
