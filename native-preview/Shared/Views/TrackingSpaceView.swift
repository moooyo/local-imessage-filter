import DealRadarCore
import SwiftUI

/// One row per tracked campaign, ordered newest-added first, with unsettled prior periods inline & context menu.
public struct TrackedCampaignRowView: View {
    let row: TrackedCampaignRow
    let store: SyntheticWorkspaceStore?
    let onOpenReminder: (() -> Void)?
    let onOpenProgress: (() -> Void)?

    public init(
        row: TrackedCampaignRow,
        store: SyntheticWorkspaceStore? = nil,
        onOpenReminder: (() -> Void)? = nil,
        onOpenProgress: (() -> Void)? = nil
    ) {
        self.row = row
        self.store = store
        self.onOpenReminder = onOpenReminder
        self.onOpenProgress = onOpenProgress
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                IssuerMarkView(issuer: row.offer.issuer, size: 22)
                Text(row.offer.title)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                SemanticTag(
                    reminderLevelDisplay(row.currentParticipation.reminderLevel),
                    tone: row.currentParticipation.reminderLevel == .mustGrab ? .warning : .neutral
                )
            }

            Text(row.offer.benefit)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .monospacedDigit()

            HStack(spacing: 8) {
                Text(row.periodLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.secondary)
                Text(row.statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
                    .monospacedDigit()

                let activePersonalCount = row.currentParticipation.personalReminders.filter(\.isActive).count
                if activePersonalCount > 0 {
                    SemanticTag("个人提醒 \(activePersonalCount)", systemImage: "alarm", tone: .accent)
                }
            }

            if let prior = row.priorPeriodNote {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("\(prior.label) · \(prior.statusText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if let store {
                if let occ = row.openOccurrence, occ.canConfirmNow {
                    Button {
                        _ = try? store.confirmOpenOccurrence(identity: occ.identity)
                    } label: {
                        Label("记录本期报名", systemImage: "checkmark.circle")
                    }
                    Button {
                        try? store.skipOccurrence(identity: occ.identity)
                    } label: {
                        Label("跳过本场", systemImage: "forward")
                    }
                }
                if let onOpenProgress {
                    Button {
                        onOpenProgress()
                    } label: {
                        Label("记录当期进度…", systemImage: "chart.bar.doc.horizontal")
                    }
                }
                if let onOpenReminder {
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
                    Label("在发现中查看原活动", systemImage: "sparkles")
                }
                Button(role: .destructive) {
                    _ = store.toggleTracking(offerId: row.offer.id)
                } label: {
                    Label("停止跟踪", systemImage: "xmark.circle")
                }
            }
        }
    }

    private var statusColor: Color {
        switch row.statusCategory {
        case .needsEnrollment: return .orange
        case .claimable: return .green
        case .inProgress, .all: return .secondary
        }
    }
}

/// Tracking space header: `列表 / 日历` switcher + multi-select phase filter chips.
public struct TrackingHeaderControlsView: View {
    @Bindable var store: SyntheticWorkspaceStore

    public init(store: SyntheticWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("跟踪视图", selection: $store.trackingDisplayMode) {
                ForEach(TrackingDisplayMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("全部") {
                        store.selectedTrackingPhases.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(store.selectedTrackingPhases.isEmpty ? .accentColor : .secondary)

                    ForEach(TrackingPhaseFilter.allCases) { phase in
                        let isOn = store.selectedTrackingPhases.contains(phase)
                        Button(phase.title) {
                            if isOn {
                                store.selectedTrackingPhases.remove(phase)
                            } else {
                                store.selectedTrackingPhases.insert(phase)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(isOn ? .accentColor : .secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Interactive multi-month Tracking Calendar backed by `CalendarPlanner.planCalendarEvents(..., options: .trackingWorkspace)`.
public struct TrackingCalendarView: View {
    @Bindable var store: SyntheticWorkspaceStore

    private let weekdayHeaders = ["一", "二", "三", "四", "五", "六", "日"]

    public init(store: SyntheticWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let events = store.calendarEvents()
        let eventsByDay = Dictionary(grouping: events, by: \.localDate)
        let monthDays = buildMonthCells(year: store.calendarYear, month: store.calendarMonth)
        let selectedEvents = eventsByDay[store.selectedCalendarDay] ?? []

        VStack(spacing: 0) {
            // Month controls
            HStack {
                Button {
                    store.shiftCalendarMonth(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("上个月")

                Spacer()

                Text("\(store.calendarYear) 年 \(store.calendarMonth) 月")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()

                Spacer()

                Button("今天") {
                    store.jumpCalendarToToday()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.shiftCalendarMonth(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("下个月")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Weekday header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)

            // Calendar day cells
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(Array(monthDays.enumerated()), id: \.offset) { _, day in
                    if let day {
                        let dayEvents = eventsByDay[day] ?? []
                        let isSelected = day == store.selectedCalendarDay
                        let isToday = day == store.referenceDate
                        Button {
                            store.selectedCalendarDay = day
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(day.day)")
                                    .font(.caption.weight(isToday || isSelected ? .bold : .regular))
                                    .foregroundStyle(isSelected ? Color.white : (isToday ? Color.accentColor : Color.primary))
                                    .monospacedDigit()
                                HStack(spacing: 2) {
                                    ForEach(Array(dayEvents.prefix(3).enumerated()), id: \.offset) { _, ev in
                                        Circle()
                                            .fill(eventDotColor(ev, isSelected: isSelected))
                                            .frame(width: 4.5, height: 4.5)
                                    }
                                }
                                .frame(height: 6)
                            }
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(
                                isSelected
                                    ? Color.accentColor
                                    : (isToday ? Color.accentColor.opacity(0.12) : Color.clear),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    } else {
                        Color.clear.frame(height: 34)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)

            Divider()

            // Selected day agenda
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(store.selectedCalendarDay.month) 月 \(store.selectedCalendarDay.day) 日 · 日程（\(selectedEvents.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Text("共本月 \(events.count) 项")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                if selectedEvents.isEmpty {
                    Text("当日无跟踪场次、截止日期或个人提醒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    Spacer()
                } else {
                    List(selectedEvents, id: \.identity.stableID) { ev in
                        Button {
                            selectCalendarEvent(ev)
                        } label: {
                            HStack(spacing: 8) {
                                if let issuer = ev.issuer {
                                    IssuerMarkView(issuer: issuer, size: 20)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ev.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(ev.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(ev.isInformational ? Color.secondary : Color.orange)
                                        if ev.isInformational {
                                            SemanticTag("仅供参考", tone: .neutral)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
            }
        }
    }

    private func eventDotColor(_ ev: CalendarEvent, isSelected: Bool) -> Color {
        if isSelected { return .white }
        if ev.isInformational { return .secondary }
        switch ev.identity {
        case .trackedOccurrence(let occ):
            return occ.kind == .personalReminder ? .purple : .orange
        case .walletExpiry:
            return .green
        default:
            return .accentColor
        }
    }

    private func selectCalendarEvent(_ ev: CalendarEvent) {
        switch ev.identity {
        case .trackedOccurrence(let occ):
            store.selectedTrackedOfferId = occ.offerID
        case .walletExpiry(let entId), .estimatedPayout(let entId):
            if let ent = store.entitlementDetail(entitlementId: entId, contextHoldingId: nil)?.entitlement,
               let oid = ent.linkedOfferId {
                store.selectedTrackedOfferId = oid
            } else {
                store.openEntitlement(id: entId, fromTitle: "跟踪日历")
            }
        default:
            break
        }
    }

    private func buildMonthCells(year: Int, month: Int) -> [CivilDate?] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1, hour: 12)),
              let range = cal.range(of: .day, in: .month, for: first) else {
            return []
        }
        let weekday = cal.component(.weekday, from: first) // 1=Sun, 2=Mon...
        let lead = (weekday + 5) % 7 // Mon=0 ... Sun=6
        var cells: [CivilDate?] = Array(repeating: nil, count: lead)
        for day in 1...range.count {
            cells.append(CivilDate(year: year, month: month, day: day))
        }
        return cells
    }
}

/// Detail surface for a tracked campaign: occurrence confirm/skip, manual progress editor, and additive reminder sheet.
public struct TrackingDetailView: View {
    let store: SyntheticWorkspaceStore
    let offerId: String
    let onOpenOfferInDiscovery: ((String) -> Void)?

    @State private var errorMessage: String?
    @State private var showProgressSheet = false
    @State private var showReminderSheet = false
    @State private var entryPreviewSheet: OfferEntry?

    public init(
        store: SyntheticWorkspaceStore,
        offerId: String,
        onOpenOfferInDiscovery: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.offerId = offerId
        self.onOpenOfferInDiscovery = onOpenOfferInDiscovery
    }

    public var body: some View {
        let rows = store.trackedCampaigns(filter: .all)
        Group {
            if let row = rows.first(where: { $0.offer.id == offerId }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        QuietCard {
                            HStack(spacing: 8) {
                                IssuerMarkView(issuer: row.offer.issuer, size: 28)
                                Text(row.offer.issuer)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    showReminderSheet = true
                                } label: {
                                    SemanticTag(
                                        reminderLevelDisplay(row.currentParticipation.reminderLevel),
                                        systemImage: "bell.badge",
                                        tone: row.currentParticipation.reminderLevel == .mustGrab ? .warning : .accent
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            Text(row.offer.title)
                                .font(.title3.weight(.semibold))
                            Text(row.offer.benefit)
                                .font(.subheadline)
                                .monospacedDigit()
                        }

                        QuietCard {
                            HStack {
                                Text("当期进度 · \(row.periodLabel)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button("记录进度") {
                                    showProgressSheet = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            Text(row.statusText)
                                .font(.subheadline)
                                .foregroundStyle(.primary)

                            if let occurrence = row.openOccurrence {
                                Divider()
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("手动报名场次：\(occurrence.periodLabel)")
                                            .font(.footnote.weight(.medium))
                                        Text(occurrence.deadlineLabel)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if occurrence.canConfirmNow {
                                        if let primaryEntry = row.offer.entries.first {
                                            EntrySplitActionControl(
                                                entry: primaryEntry,
                                                prominent: false,
                                                compact: true,
                                                onCopied: { message, url in
                                                    store.showToast(message, openURL: url)
                                                }
                                            )
                                        }

                                        Button("跳过本场") {
                                            do {
                                                try store.skipOccurrence(identity: occurrence.identity)
                                            } catch {
                                                errorMessage = error.localizedDescription
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)

                                        Button("记录本期报名") {
                                            do {
                                                _ = try store.confirmOpenOccurrence(identity: occurrence.identity)
                                            } catch {
                                                errorMessage = error.localizedDescription
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.green)
                                        .controlSize(.small)
                                    } else {
                                        SemanticTag(
                                            occurrence.enrollmentState == .skipped ? "已跳过" : "已报名",
                                            systemImage: occurrence.enrollmentState == .skipped ? "forward" : "checkmark",
                                            tone: occurrence.enrollmentState == .skipped ? .neutral : .positive
                                        )
                                    }
                                }
                            }

                            if let progress = row.headlineProgress {
                                Divider()
                                LabeledContent("最新进度", value: progress.label)
                                    .font(.footnote)
                                if let cutoff = progress.cutoffDate {
                                    LabeledContent("统计截止", value: cutoff.isoString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        // Personal reminders preview card
                        let activePersonal = row.currentParticipation.personalReminders.filter { $0.deletedAt == nil }
                        QuietCard {
                            HStack {
                                Label("提醒与个人定时", systemImage: "alarm")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button("管理提醒") {
                                    showReminderSheet = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Text("官方规则：\(reminderLevelDisplay(row.currentParticipation.reminderLevel)) · 个人提醒 \(activePersonal.filter(\.enabled).count) 条（独立叠加）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(activePersonal, id: \.id) { pr in
                                HStack {
                                    Image(systemName: pr.enabled ? "bell.fill" : "bell.slash")
                                        .font(.caption)
                                        .foregroundStyle(pr.enabled ? Color.accentColor : Color.secondary)
                                    Text(pr.label ?? "个人提醒")
                                        .font(.footnote.weight(.medium))
                                    Spacer()
                                    Text(String(pr.fireAt.prefix(16)).replacingOccurrences(of: "T", with: " "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }

                        if let prior = row.priorPeriodNote {
                            QuietCard {
                                Text("历史未结清周期")
                                    .font(.subheadline.weight(.semibold))
                                LabeledContent(prior.label, value: prior.statusText)
                                    .font(.footnote)
                            }
                        }

                        QuietCard {
                            HStack(spacing: 10) {
                                if let onOpenOfferInDiscovery {
                                    Button("在发现中查看原活动") {
                                        onOpenOfferInDiscovery(row.offer.id)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                Button("停止跟踪", role: .destructive) {
                                    _ = store.toggleTracking(offerId: row.offer.id)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(16)
                }
                .navigationTitle(row.offer.title)
                .sheet(isPresented: $showProgressSheet) {
                    ManualProgressEditorSheet(store: store, offerId: row.offer.id, offerTitle: row.offer.title)
                }
                .sheet(isPresented: $showReminderSheet) {
                    TrackingReminderSheet(store: store, offerId: row.offer.id)
                }
                .sheet(isPresented: Binding(
                    get: { entryPreviewSheet != nil },
                    set: { if !$0 { entryPreviewSheet = nil } }
                )) {
                    if let entry = entryPreviewSheet {
                        EntryLinkSheet(entry: entry, campaignTitle: row.offer.title)
                    }
                }
            } else {
                ContentUnavailableView(
                    "请选择跟踪活动",
                    systemImage: "calendar.badge.checkmark",
                    description: Text("在列表中选择正在跟踪的活动以记录报名、进度或管理提醒。")
                )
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
}

// MARK: - Tracking Sheets (Progress & Additive Reminder Sheet)

private struct ManualProgressEditorSheet: View {
    let store: SyntheticWorkspaceStore
    let offerId: String
    let offerTitle: String
    @Environment(\.dismiss) private var dismiss

    @State private var label = ""
    @State private var numericValue = ""
    @State private var unit: MeasureUnit = .count
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记录当期进度 · \(offerTitle)")
                .font(.headline)

            Form {
                TextField("进度说明（如：已完成 3 / 5 笔）", text: $label)
                TextField("数值（选填）", text: $numericValue)
                Picker("单位", selection: $unit) {
                    Text("次 / 笔").tag(MeasureUnit.count)
                    Text("人民币 (¥)").tag(MeasureUnit.cny)
                    Text("积分 / 点").tag(MeasureUnit.points)
                }
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存进度") {
                    let qty: ScaledQuantity? = Double(numericValue.trimmingCharacters(in: .whitespacesAndNewlines)).map {
                        ScaledQuantity(double: $0, unit: unit)
                    }
                    do {
                        try store.recordProgress(
                            offerId: offerId,
                            label: label.isEmpty ? "手动记录进度" : label,
                            value: qty,
                            cutoffDate: store.referenceDate
                        )
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

/// Full Reminder Sheet supporting official `关 / 开 / 必抢` (including opt-in for `fit == .pending` M1=B)
/// plus independent additive personal reminders (persisted via `WalletRepository.savePersonalReminder`).
public struct TrackingReminderSheet: View {
    let store: SyntheticWorkspaceStore
    let offerId: String
    @Environment(\.dismiss) private var dismiss

    @State private var showAddPersonalForm = false
    @State private var personalFireDate: Date =
        CivilDate(year: 2026, month: 12, day: 19).date(in: "Asia/Shanghai", hour: 9, minute: 30) ?? Date()
    @State private var personalLabel = "提醒自己提前检查名额"
    @State private var errorMessage: String?

    public init(store: SyntheticWorkspaceStore, offerId: String) {
        self.store = store
        self.offerId = offerId
    }

    public var body: some View {
        let detail = store.offerDetail(offerId: offerId)
        let currentLevel = detail?.reminderLevel ?? .off
        let isTimedDrop = detail?.offer.category == .timedDrop
        let isPendingFit = detail?.fitStatus == .pending

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("提醒设置 · \(detail?.offer.title ?? "")")
                    .font(.headline)
                Spacer()
                Button("完成") { dismiss() }
            }

            if isPendingFit {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("当前活动资格为「待定」，仍可主动开启提醒；触发前请先核实是否收到定向邀请或满足持卡条件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Official reminder rule selector
            QuietCard {
                Text("官方规则提醒")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    levelButton("关", level: .off, current: currentLevel)
                    levelButton("开（常规）", level: .normal, current: currentLevel)
                    if isTimedDrop {
                        levelButton("必抢（免打扰穿透）", level: .mustGrab, current: currentLevel)
                    }
                }
                Text(
                    isTimedDrop
                        ? "截止前 1 天、1 小时提醒，开抢前 10 分钟提醒；「必抢」在免打扰时段按时提醒。"
                        : "截止前 1 天、1 小时提醒（纯日期按白天提醒）。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // Independent additive personal reminders
            QuietCard {
                HStack {
                    Label("个人定时提醒", systemImage: "alarm")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(showAddPersonalForm ? "收起" : "添加个人提醒") {
                        showAddPersonalForm.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if showAddPersonalForm {
                    VStack(alignment: .leading, spacing: 8) {
                        DatePicker("提醒时间", selection: $personalFireDate, displayedComponents: [.date, .hourAndMinute])
                        TextField("备注标签", text: $personalLabel)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            Button("保存个人提醒") {
                                do {
                                    _ = try store.savePersonalReminder(
                                        offerId: offerId,
                                        fireAt: personalFireDate,
                                        label: personalLabel
                                    )
                                    showAddPersonalForm = false
                                    errorMessage = nil
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                let reminders = detail?.personalReminders ?? []
                if reminders.isEmpty {
                    Text("尚未设置个人定时提醒。添加后会自动投影到跟踪日历。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(reminders, id: \.id) { pr in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { pr.enabled },
                                set: { next in
                                    try? store.togglePersonalReminder(offerId: offerId, id: pr.id, enabled: next)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(pr.label ?? "个人提醒")
                                    .font(.footnote.weight(.medium))
                                Text(String(pr.fireAt.prefix(16)).replacingOccurrences(of: "T", with: " "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Button(role: .destructive) {
                                try? store.deletePersonalReminder(offerId: offerId, id: pr.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func levelButton(_ title: String, level: ReminderLevel, current: ReminderLevel) -> some View {
        Button(title) {
            do {
                try store.setReminderLevel(offerId: offerId, level: level)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .buttonStyle(.bordered)
        .tint(current == level ? .accentColor : .secondary)
    }
}
