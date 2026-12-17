import DealRadarCore
import SwiftUI

/// Compact 2-line tracked campaign row matching `trackRow()` in `docs/design/tracking.js`.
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
        HStack(alignment: .top, spacing: 10) {
            IssuerMarkView(issuer: row.offer.issuer, size: 24)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                // Line 1: Title + Issuer + Phase Badge
                HStack(spacing: 6) {
                    Text(row.offer.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(row.isStopped ? DRColor.dim : DRColor.ink)
                        .lineLimit(1)

                    Text(row.offer.issuer)
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    SemanticTag(phaseBadgeTitle, tone: phaseBadgeTone)
                        .fixedSize()
                }

                // Line 2: Merged period + status + compact inline quick action
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text(row.statusText)
                            .foregroundStyle(row.isStopped ? DRColor.dim : DRColor.ink)
                        if !row.periodLabel.isEmpty, row.periodLabel != row.statusText {
                            Text("·")
                                .foregroundStyle(DRColor.dim.opacity(0.6))
                            Text(row.periodLabel)
                                .foregroundStyle(DRColor.dim)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .lineLimit(1)

                    Spacer(minLength: 4)

                    quickActionButton
                }

                // Optional Line 3: Clickable plum prior-period unsettled award link
                if let prior = row.priorPeriodNote, let onOpenPriorPeriod {
                    Button(action: onOpenPriorPeriod) {
                        HStack(spacing: 4) {
                            Text("\(prior.label) · \(prior.statusText)")
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DRColor.plum)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(DRColor.lav, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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

    private var phaseBadgeTitle: String {
        if row.isStopped { return "已停止" }
        if row.phases.contains(.needsEnrollment) {
            if fitStatus == .ineligible { return "不适用" }
            return fitStatus == .pending ? "待核对" : "待报名"
        }
        if row.phases.contains(.claimable) { return "待领取" }
        if row.phases.contains(.promised) { return "待发放" }
        if row.phases.contains(.inProgress) { return "进行中" }
        return "历史"
    }

    private var phaseBadgeTone: SemanticTag.Tone {
        if row.isStopped || phaseBadgeTitle == "不适用" { return .neutral }
        if row.phases.contains(.needsEnrollment) || row.phases.contains(.claimable) { return .warning }
        if row.phases.contains(.promised) { return .accent }
        if row.phases.contains(.inProgress) { return .positive }
        return .neutral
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

/// The tracking list's secondary actions are sized independently of detail-pane buttons.
private struct TrackingRowActionStyle: ButtonStyle {
    let isRowSelected: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 25)
            .background(isRowSelected ? DRColor.paper : DRColor.tint, in: Capsule())
            .overlay {
                Capsule()
                    .fill(DRColor.accent.opacity(isHovered ? 0.1 : 0))
                    .allowsHitTesting(false)
            }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// Header controls for Tracking (`列表 | 日历` + `"最近加入优先"` + borderless horizontal phase pills).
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
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("跟踪视图")

                Spacer()

                if store.trackingDisplayMode == .list {
                    Text("最近加入优先")
                        .font(.system(size: 12))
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
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 9)
    }

    private func chipButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DRColor.accent : DRColor.dim)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(isSelected ? DRColor.tint : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Interactive multi-month Tracking Calendar matching `calendar()` in `docs/design/tracking.js` + `tracking.css`.
/// Renders 62pt day cells with inline Chinese event labels and active filter bar.
public struct TrackingCalendarView: View {
    @Bindable var store: WorkspaceStore
    let onSelectEventOffer: ((String, String?) -> Void)?

    private let weekdayHeaders = ["一", "二", "三", "四", "五", "六", "日"]

    public init(store: WorkspaceStore, onSelectEventOffer: ((String, String?) -> Void)? = nil) {
        self.store = store
        self.onSelectEventOffer = onSelectEventOffer
    }

    public var body: some View {
        let events = store.calendarEvents()
        let eventsByDay = Dictionary(grouping: events, by: \.localDate)
        let monthDays = buildMonthCells(year: store.calendarYear, month: store.calendarMonth)
        let selectedEvents = eventsByDay[store.selectedCalendarDay] ?? []

        VStack(spacing: 0) {
            // Compact month navigation bar: [<] 2026 年 12 月 [>]   今天
            HStack(spacing: 8) {
                Button {
                    store.shiftCalendarMonth(by: -1)
                    focusSelectedDay()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .frame(width: 26, height: 26)
                        .background(DRColor.hover, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("上个月")

                Text("\(String(store.calendarYear)) 年 \(store.calendarMonth) 月")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(minWidth: 108)

                Button {
                    store.shiftCalendarMonth(by: 1)
                    focusSelectedDay()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .frame(width: 26, height: 26)
                        .background(DRColor.hover, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下个月")

                Spacer()

                Button("今天") {
                    store.jumpCalendarToToday()
                    focusSelectedDay()
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            // Active phase filter banner (`.calFilterBar`)
            if !store.selectedTrackingPhases.isEmpty {
                let names = TrackingPhaseFilter.allCases.filter { store.selectedTrackingPhases.contains($0) }
                    .map(\.title).joined(separator: "、")
                HStack {
                    Text("已按「\(names)」筛选 · 本月 \(events.count) 项")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DRColor.accent)
                    Spacer()
                    Button("显示全部") {
                        store.selectedTrackingPhases.removeAll()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(DRColor.tint.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            // Weekday row
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 5)

            // 62pt day cells with Chinese labels
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                    ForEach(Array(monthDays.enumerated()), id: \.offset) { _, maybeDate in
                        if let date = maybeDate {
                            let dayEvents = eventsByDay[date] ?? []
                            let isSelected = date == store.selectedCalendarDay
                            let isToday = date == store.referenceDate

                            Button {
                                store.selectedCalendarDay = date
                                if let first = dayEvents.first {
                                    focusCalendarEvent(first)
                                } else {
                                    store.selectedTrackedOfferId = nil
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text("\(date.day)")
                                            .font(.system(size: 12, weight: isToday || isSelected ? .bold : .medium))
                                            .foregroundStyle(isSelected ? DRColor.accent : (isToday ? DRColor.solid : DRColor.ink))
                                            .monospacedDigit()
                                        Spacer()
                                    }

                                    if let first = dayEvents.first {
                                        HStack(spacing: 2) {
                                            Text(shortCalendarLabel(first))
                                                .lineLimit(1)
                                            if dayEvents.count > 1 {
                                                Text("+\(dayEvents.count - 1)")
                                                    .fixedSize()
                                            }
                                        }
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(dayEvents.allSatisfy(\.isInformational) ? DRColor.plum : DRColor.accent)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
                                .background(
                                    isSelected ? DRColor.tint : DRColor.hover,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? DRColor.accent : (isToday ? DRColor.accent.opacity(0.45) : .clear),
                                            lineWidth: 1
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
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                        Spacer()
                    }
                    .padding(.top, 12)

                    if selectedEvents.isEmpty {
                        Text(store.selectedTrackingPhases.isEmpty ? "这天没有安排。" : "当前状态筛选下，这天没有安排。")
                            .font(.system(size: 12.5))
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
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(DRColor.ink)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(ev.subtitle)
                                                .font(.system(size: 12))
                                                .foregroundStyle(ev.isInformational ? DRColor.plum : DRColor.dim)
                                            if ev.isInformational {
                                                SemanticTag("仅供参考", tone: .plum)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DRColor.dim)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 20)
            }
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
            selectOffer(occurrence.offerID, periodKey: occurrence.periodKey)
            return true
        case .walletExpiry(let id), .overduePayoutCheck(let id), .estimatedPayout(let id):
            if let entitlement = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement,
               let offerID = entitlement.linkedOfferId, store.trackedCampaign(offerId: offerID) != nil {
                selectOffer(offerID, periodKey: entitlement.periodKey)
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

    private func selectOffer(_ id: String, periodKey: String?) {
        store.selectedTrackedOfferId = id
        onSelectEventOffer?(id, periodKey)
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

/// Editorial Tracking Detail view matching `trackDetail()` in `docs/design/tracking.js`.
/// Pure paper canvas, distinct `.period` tinted blocks with focus highlight, progress logs disclosure,
/// stopped banner, and fixed bottom `ActionDockBar`.
public struct TrackingDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    let focusedPeriodKey: String?
    let onOpenOfferInDiscovery: ((String) -> Void)?

    @State private var errorMessage: String?
    @State private var showProgressSheet = false
    @State private var showReminderSheet = false
    @State private var showProgressLogs = false

    public init(
        store: WorkspaceStore,
        offerId: String,
        focusedPeriodKey: String? = nil,
        onOpenOfferInDiscovery: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.offerId = offerId
        self.focusedPeriodKey = focusedPeriodKey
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

                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            RecordIdentityHeaderView(
                                issuer: row.offer.issuer,
                                subtitle: row.offer.title,
                                onTapIssuer: {
                                    store.openInstitution(IssuerRegistry.canonicalKey(for: row.offer.issuer))
                                }
                            ) {
                                if row.isStopped {
                                    SemanticTag("已停止", tone: .neutral)
                                } else {
                                    Menu {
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
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DRColor.ink)
                                            .frame(width: 34, height: 34)
                                            .background(DRColor.hover, in: Circle())
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .help("跟踪操作")
                                }
                            }

                            Text(row.offer.title)
                                .font(.system(size: 25, weight: .bold))
                                .tracking(-0.5)
                                .foregroundStyle(DRColor.ink)
                                .padding(.top, 18)

                            Text("\(row.offer.benefit)\(row.offer.cadence.map { " · \($0)" } ?? "")")
                                .font(.system(size: 13.5))
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                                .padding(.top, 4)

                            if row.isStopped {
                                Text("已停止后续跟踪，已保留历史与未结奖励。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(DRColor.dim)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .padding(.top, 14)
                            }

                            // Prior unsettled period card (if any)
                            if let prior = row.priorPeriodNote {
                                let isFocused = focusedPeriodKey == prior.periodKey
                                periodCard(
                                    title: prior.label,
                                    tagText: "上期未结",
                                    tagTone: .plum,
                                    isFocused: isFocused
                                ) {
                                    Text(prior.statusText)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(DRColor.ink)
                                    linkedAwards(for: row, periodKey: prior.periodKey)
                                }
                                .padding(.top, 16)
                            }

                            // Current period card
                            let currentFocused = focusedPeriodKey == row.currentParticipation.periodKey
                            let status = periodStatus(for: row, fitStatus: fitStatus)
                            periodCard(
                                title: row.periodLabel,
                                tagText: status.title,
                                tagTone: status.tone,
                                isFocused: currentFocused
                            ) {
                                linkedAwards(for: row, periodKey: row.currentParticipation.periodKey)
                                if let progress = row.headlineProgress {
                                    Text(progress.label)
                                        .font(.system(size: 22, weight: .bold))
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                    if let cutoff = progress.cutoffDate {
                                        Text("截至 \(cutoff.isoString)")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }
                                    if row.canRecordProgress {
                                        Button("记录进度") {
                                            showProgressSheet = true
                                        }
                                        .buttonStyle(.drSecondary)
                                    }
                                } else if let occ = row.openOccurrence {
                                    if !occ.deadlineLabel.isEmpty, occ.deadlineLabel != row.periodLabel {
                                        Text(occ.deadlineLabel)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }

                                    if occ.canConfirmNow, fitStatus == .eligible {
                                        HStack(spacing: 8) {
                                            if let primaryEntry = row.offer.entries.first {
                                                EntrySplitActionControl(
                                                    entry: primaryEntry,
                                                    prominent: true,
                                                    compact: true,
                                                    onCopied: { msg, url in store.showToast(msg, openURL: url) },
                                                    posterImageURL: store.posterImageURL(for: row.offer),
                                                    onOpenPoster: { store.openOffer(id: row.id, fromTitle: "跟踪") }
                                                )
                                            }
                                            Button("我已报名") {
                                                do {
                                                    _ = try store.confirmOpenOccurrence(identity: occ.identity)
                                                    store.scheduleNotificationReconcile()
                                                } catch {
                                                    errorMessage = error.localizedDescription
                                                }
                                            }
                                            .buttonStyle(.drCompactSecondary)

                                            Button("跳过本场") {
                                                do {
                                                    try store.skipOccurrence(identity: occ.identity)
                                                    store.scheduleNotificationReconcile()
                                                } catch {
                                                    errorMessage = error.localizedDescription
                                                }
                                            }
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(DRColor.dim)
                                            .buttonStyle(.plain)
                                        }
                                    } else if occ.canConfirmNow, fitStatus == .pending {
                                        Text("资格待核对 · 请先确认条件再报名。")
                                            .font(.system(size: 13))
                                            .foregroundStyle(DRColor.gold)
                                        Button("核对资格") { openOriginalOffer(row.id) }
                                            .buttonStyle(.drCompactSecondary)
                                    }
                                } else {
                                    Text(row.offer.path ?? row.statusText)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(DRColor.dim)
                                    if !row.isStopped, award == nil, !row.phases.contains(.claimable) {
                                        HStack(spacing: 8) {
                                            if let entry = row.offer.entries.first {
                                                EntrySplitActionControl(
                                                    entry: entry,
                                                    prominent: false,
                                                    compact: true,
                                                    onCopied: { msg, url in store.showToast(msg, openURL: url) },
                                                    posterImageURL: store.posterImageURL(for: row.offer),
                                                    onOpenPoster: { store.openOffer(id: row.id, fromTitle: "跟踪") }
                                                )
                                            }
                                            if row.canRecordProgress {
                                                Button("记录进度") { showProgressSheet = true }
                                                    .buttonStyle(.drCompactSecondary)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.top, 16)

                            // Progress logs disclosure
                            if !progressLogs.isEmpty {
                                EditorialDisclosure("进度记录（\(progressLogs.count)）", isExpanded: $showProgressLogs) {
                                    ForEach(progressLogs.reversed(), id: \.id) { snap in
                                        HStack {
                                            Text(snap.label)
                                                .font(.system(size: 13))
                                                .foregroundStyle(DRColor.ink)
                                            Spacer()
                                            if let cutoff = snap.cutoffDate {
                                                Text(cutoff.isoString)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(DRColor.dim)
                                                    .monospacedDigit()
                                            }
                                        }
                                    }
                                }
                                .padding(.top, 16)
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.top, 24)
                        .padding(.bottom, 32)
                    }

                    // Fixed bottom ActionDockBar
                    ActionDockBar {
                        Button("查看原活动") {
                            openOriginalOffer(row.id)
                        }
                        .buttonStyle(.drSecondary)

                        if row.isStopped {
                            Button("恢复跟踪") {
                                _ = store.toggleTracking(offerId: row.offer.id)
                            }
                            .buttonStyle(.drPrimary)
                        } else if let award {
                            Button("查看权益") {
                                store.openEntitlement(id: award.id, fromTitle: "跟踪")
                            }
                            .buttonStyle(.drSecondary)
                        } else {
                            Button {
                                showReminderSheet = true
                            } label: {
                                Label("提醒 · \(remLabel)", systemImage: "bell")
                            }
                            .buttonStyle(remLabel == "关" ? .drNeutral : .drPrimary)
                        }
                    }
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
            .buttonStyle(.drSecondary)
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
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                Spacer()
                SemanticTag(tagText, tone: tagTone)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DRColor.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isFocused ? DRColor.accent : .clear, lineWidth: 1.5)
        )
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

// MARK: - Tracking Sheets (Stepper Progress & Dynamic Additive Reminder Sheet)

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
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("记录当期进度")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Text(offerTitle)
                .font(.system(size: 13))
                .foregroundStyle(DRColor.dim)

            // Large circular stepper matching `.stepper` in design.css
            HStack(spacing: 22) {
                Spacer()
                Button {
                    countValue = max(0, countValue - 1)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .frame(width: 40, height: 40)
                        .background(DRColor.page, in: Circle())
                }
                .buttonStyle(.plain)

                Text("\(countValue) 笔")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(minWidth: 72)

                Button {
                    countValue += 1
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                        .frame(width: 40, height: 40)
                        .background(DRColor.tint, in: Circle())
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.vertical, 6)

            VStack(spacing: 10) {
                TextField("补充说明（选填，留空自动记为「已记 \(countValue) 笔」）", text: $label)
                    .textFieldStyle(.roundedBorder)
                DatePicker("截至日期", selection: $cutoffDate, displayedComponents: .date)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                Spacer()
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
            }
        }
        .padding(20)
        .frame(width: 410)
        .background(DRColor.paper)
    }
}

/// Additive reminder sheet (M1/M3) with segmented official rule picker + dynamic default personal date.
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
            HStack {
                Text("提醒设置")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            if let detail {
                Text("\(detail.offer.issuer) · \(detail.offer.title)")
                    .font(.system(size: 13))
                    .foregroundStyle(DRColor.dim)

                if detail.fitStatus == .pending {
                    HStack(spacing: 8) {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(DRColor.gold)
                        Text("当前资格为「待定」，开启提醒后请在参与前核实适用条件。")
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.gold)
                    }
                    .padding(10)
                    .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if detail.offer.deadline != nil || detail.offer.planningRules?.enrollmentDeadline != nil
                    || detail.offer.planningRules?.additionalEnrollmentDeadlines?.isEmpty == false
                    || detail.offer.planningRules?.dropSchedule != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("官方规则提醒")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DRColor.ink)

                        let allowsMustGrab = detail.fitStatus == .eligible && detail.offer.planningRules?.dropSchedule != nil
                        DRSegmentedControl(selection: Binding(
                            get: { detail.reminderLevel },
                            set: { level in updateReminder { try store.setReminderLevel(offerId: offerId, level: level) } }
                        ), options: allowsMustGrab ? [.off, .normal, .mustGrab] : [.off, .normal], fillsWidth: true) { level in
                            switch level {
                            case .off: "关"
                            case .normal: "开"
                            case .mustGrab: "必抢"
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("官方规则提醒")

                        if detail.reminderLevel != .off {
                            Text(detail.reminderLevel == .mustGrab
                                 ? "开抢前 10 分钟 · 时间敏感通知，免打扰期间也会提醒"
                                 : "按官方日期或时间安排 · 遵循免打扰时段")
                                .font(.system(size: 12))
                                .foregroundStyle(DRColor.accent)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DRColor.tint.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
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
                                        .font(.system(size: 13, weight: .medium))
                                    if let fireDate = ISO8601Timestamp.date(from: pr.fireAt) {
                                        Text(fireDate.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 11.5))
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
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    DatePicker("提醒时间", selection: $personalFireDate, displayedComponents: [.date, .hourAndMinute])
                    TextField("备注（选填）", text: $personalLabel)
                        .textFieldStyle(.roundedBorder)

                    Button("添加个人提醒") {
                        updateReminder {
                            try store.savePersonalReminder(offerId: offerId, fireAt: personalFireDate, label: personalLabel)
                            personalLabel = ""
                        }
                    }
                    .buttonStyle(.drCompactSecondary)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }
        }
        .padding(20)
        .frame(width: 450)
        .background(DRColor.paper)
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
