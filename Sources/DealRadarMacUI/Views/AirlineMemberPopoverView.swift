import DealRadarCore
import SwiftUI

/// Two-level Airline Member Account Popover matching `airline.js` + `airline.css`:
/// Level 1 (`账户速览`): multi-account switcher, stale-login banner, 3 full-width clickable metric rows,
/// `查看全部到期明细`, and bottom quick bar for account details and calibration.
/// Level 2 (`到期明细`): 4-way segmented unit filter (`全部 | 可兑换里程 | 定级里程 | 定级航段`),
/// year-grouped 2-column timeline (left 96pt date + amber countdown, right event cards with `.focus` highlight),
/// reminder schedule card, and tier-expiry footnote.
public struct AirlineMemberPopoverView: View {
    public enum UnitFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case redeemable = "可兑换里程"
        case qualifyingMiles = "定级里程"
        case qualifyingSegments = "定级航段"
        public var id: String { rawValue }

        func includes(_ event: AirlineValidityEvent) -> Bool {
            switch self {
            case .all: true
            case .redeemable: event.kind == .redeemableExpiry
            case .qualifyingMiles: event.qualifyingMilesRolloff != nil || event.hasEvaluationCutoff
            case .qualifyingSegments: event.qualifyingSegmentsRolloff != nil || event.hasEvaluationCutoff
            }
        }
    }

    private enum Page {
        case summary
        case validity
    }

    let store: WorkspaceStore
    let institutionKey: String?
    let onOpenInWallet: (String) -> Void
    let onEditHolding: ((HoldingRecord) -> Void)?
    let onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var page: Page = .summary
    @State private var selectedAccountId: String?
    @State private var unitFilter: UnitFilter = .all
    @State private var focusedEvent: AirlineEventIdentity?
    @State private var hoveredMetric: UnitFilter?
    @State private var showCalibration = false
    @State private var calibrationInput = ""
    @State private var errorMessage: String?

    public init(
        store: WorkspaceStore,
        institutionKey: String?,
        accountId: String? = nil,
        initialFocus: AirlineEventIdentity? = nil,
        onOpenInWallet: @escaping (String) -> Void,
        onEditHolding: ((HoldingRecord) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.institutionKey = institutionKey
        _selectedAccountId = State(initialValue: accountId)
        _page = State(initialValue: initialFocus == nil ? .summary : .validity)
        _focusedEvent = State(initialValue: initialFocus)
        self.onOpenInWallet = onOpenInWallet
        self.onEditHolding = onEditHolding
        self.onClose = onClose
    }

    public var body: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: institutionKey)
        let active = accounts.first(where: { $0.id == selectedAccountId }) ?? accounts.first

        VStack(spacing: 0) {
            if let acc = active {
                headerBar(acc: acc, accounts: accounts)

                Rectangle().fill(DRColor.line).frame(height: 1)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if page == .summary {
                                summaryBody(acc)
                            } else {
                                validityBody(acc)
                            }
                        }
                        .padding(16)
                    }
                    .id(acc.id + (page == .summary ? ".summary" : ".validity"))
                    .onAppear {
                        if let focusedEvent, page == .validity {
                            proxy.scrollTo(focusedEvent.localDate, anchor: .top)
                        }
                    }
                }

                if page == .summary {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    summaryFooterBar(acc)
                }
            } else {
                WorkspaceEmptyStateView(
                    title: "暂无航司会员账户",
                    message: "在卡包中添加航司会籍后，可在此查看里程与到期日程。",
                    systemImage: "airplane"
                )
            }
        }
    }

    private func headerBar(acc: AirlineAccountProjection, accounts: [AirlineAccountProjection]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if page == .validity {
                    Button {
                        focusedEvent = nil
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { page = .summary }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DRColor.ink)
                            .frame(width: 28, height: 28)
                            .background(DRColor.hover, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("返回账户速览")
                } else {
                    IssuerMarkView(issuer: acc.entitlement.issuer, size: 34)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(page == .validity ? "到期明细" : acc.entitlement.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)

                    let meta = acc.entitlement.airlineMetadata
                    if page == .validity {
                        Text(acc.entitlement.title)
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    } else {
                        let tier = meta.eliteTier ?? "会员"
                        Text(meta.tierExpiresAt.map { "\(tier) · 有效至 \($0.isoString)" } ?? tier)
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    if let caption = timeCaption(meta) {
                        Text(caption)
                            .font(.system(size: 11))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }

                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") {
                    if let onClose { onClose() } else { dismiss() }
                }
            }

            if accounts.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(accounts) { item in
                            let on = item.id == acc.id
                            Button(item.holding?.name ?? item.entitlement.title) {
                                selectedAccountId = item.id
                                focusedEvent = nil
                                showCalibration = false
                                errorMessage = nil
                            }
                            .font(.system(size: 12, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? DRColor.accent : DRColor.dim)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(on ? DRColor.tint : DRColor.page, in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Level 1: Summary

    @ViewBuilder
    private func summaryBody(_ acc: AirlineAccountProjection) -> some View {
        let meta = acc.entitlement.airlineMetadata
        let isStale = meta.sessionNeedsReauth

        if isStale {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DRColor.gold)
                VStack(alignment: .leading, spacing: 2) {
                    Text("官方登录已失效 · 当前为历史快照")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DRColor.gold)
                    Text("到期预测已暂停，重新登录后恢复自动核对。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
            }
            .padding(11)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if meta.redeemableBatchesPendingVerification {
            Label("可兑换里程已校准，批次仍待核实", systemImage: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(DRColor.dim)
        }

        let today = accountToday(acc)
        let upcoming = acc.validityEvents.filter { $0.localDate >= today }
        let mileageBalance = acc.entitlement.logs.contains { $0.deletedAt == nil && $0.unit == .miles }
            ? acc.redeemableBalance.formattedString : "未刷新"
        VStack(spacing: 0) {
            metricSummaryRow(.redeemable, value: mileageBalance,
                             nextEvent: upcoming.first(where: UnitFilter.redeemable.includes), today: today)
            metricSummaryRow(.qualifyingMiles, value: meta.qualifyingMiles?.formattedString ?? "未刷新",
                             nextEvent: upcoming.first(where: UnitFilter.qualifyingMiles.includes), today: today)
            metricSummaryRow(.qualifyingSegments, value: meta.qualifyingSegments.map { "\($0.decimalValue.formatted()) 航段" } ?? "未刷新",
                             nextEvent: upcoming.first(where: UnitFilter.qualifyingSegments.includes), today: today)
        }

        if showCalibration {
            VStack(alignment: .leading, spacing: 8) {
                Text("校准可兑换里程余额")
                    .font(.system(size: 12.5, weight: .semibold))
                HStack(spacing: 8) {
                    TextField("输入最新里程", text: $calibrationInput)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") {
                        guard let val = Double(calibrationInput.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 0 else {
                            errorMessage = "请输入有效非负里程数字。"
                            return
                        }
                        do {
                            try store.calibrateBalance(entitlementId: acc.id, newBalance: val)
                            showCalibration = false
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.drCompactSecondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(DRColor.danger)
                }
            }
            .padding(12)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        Button {
            openValidity(.all)
        } label: {
            HStack {
                Text("查看全部到期明细")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func metricSummaryRow(_ filter: UnitFilter, value: String, nextEvent: AirlineValidityEvent?, today: CivilDate) -> some View {
        Button { openValidity(filter) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(filter.rawValue)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                    if let event = nextEvent {
                        HStack(spacing: 4) {
                            if let near = nearLabel(event.localDate, today: today) {
                                Text(near)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(DRColor.gold)
                            }
                            let description = eventDescription(event, filter: filter) ?? eventTitle(event)
                            Text("\(shortDate(event.localDate, today: today)) · \(description)")
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                        .font(.system(size: 11.5))
                    } else {
                        Text(filter == .redeemable ? "暂无已核实批次" : "暂无已核实有效期")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 11)
            .background(hoveredMetric == filter ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                Rectangle().fill(DRColor.line).frame(height: 1).padding(.horizontal, 10)
                    .opacity(hidesDivider(before: filter) ? 0 : 1)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredMetric = filter
            } else if hoveredMetric == filter {
                hoveredMetric = nil
            }
        }
    }

    private func hidesDivider(before filter: UnitFilter) -> Bool {
        hoveredMetric == filter
            || hoveredMetric == .redeemable && filter == .qualifyingMiles
            || hoveredMetric == .qualifyingMiles && filter == .qualifyingSegments
    }

    private func openValidity(_ filter: UnitFilter) {
        unitFilter = filter
        focusedEvent = nil
        hoveredMetric = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { page = .validity }
    }

    private func summaryFooterBar(_ acc: AirlineAccountProjection) -> some View {
        HStack(spacing: 12) {
            if let holding = acc.holding, let onEditHolding {
                Button("账户资料") { onEditHolding(holding) }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(DRColor.dim)
                    .buttonStyle(.plain)
            } else {
                Button("在卡包打开") { onOpenInWallet(acc.entitlement.id) }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(DRColor.dim)
                    .buttonStyle(.plain)
            }

            Button("校准里程") {
                calibrationInput = NSDecimalNumber(decimal: acc.redeemableBalance.decimalValue).stringValue
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { showCalibration.toggle() }
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)

            Spacer()

        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    // MARK: - Level 2: Year-Grouped 2-Column Validity Timeline

    @ViewBuilder
    private func validityBody(_ acc: AirlineAccountProjection) -> some View {
        let meta = acc.entitlement.airlineMetadata
        DRSegmentedControl(selection: $unitFilter, options: UnitFilter.allCases, fillsWidth: true, title: \.rawValue)
            .accessibilityLabel("到期类别")
            .onChange(of: unitFilter) { _, _ in focusedEvent = nil }

        if meta.sessionNeedsReauth {
            Text("官方登录已失效。重新核实前不显示到期预测，也不新增提醒。")
                .font(.system(size: 12.5))
                .foregroundStyle(DRColor.gold)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 11))
        } else {
            let today = accountToday(acc)
            let filtered = acc.validityEvents.filter(unitFilter.includes)
            if filtered.isEmpty {
                let batchUnverified = meta.redeemableBatchesPendingVerification && unitFilter == .redeemable
                Text(batchUnverified ? "可兑换里程已校准，批次仍待核实。" : "当前类别暂无已核实的到期事件。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                let byYear = Dictionary(grouping: filtered, by: { $0.localDate.year })
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(byYear.keys.sorted(), id: \.self) { year in
                        let byDate = Dictionary(grouping: byYear[year] ?? [], by: \.localDate)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(String(year)) 年")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                                .padding(.bottom, 7)
                            ForEach(byDate.keys.sorted(), id: \.self) { date in
                                validityDateRow(date, events: byDate[date] ?? [], today: today)
                                    .id(date)
                            }
                        }
                    }
                }
                if unitFilter == .all,
                   let event = filtered.first(where: { $0.identity == focusedEvent })
                    ?? filtered.first(where: { $0.localDate >= today }) {
                    reminderPlan(for: event, today: today)
                }
                if filtered.contains(where: \.hasEvaluationCutoff) {
                    Text("定级考核截止不等同于会员等级失效。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DRColor.dim)
                }
            }
        }
    }

    private func validityDateRow(_ date: CivilDate, events: [AirlineValidityEvent], today: CivilDate) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(date.month) 月 \(date.day) 日")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                if let near = nearLabel(date, today: today) {
                    Text(near)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DRColor.gold)
                }
            }
            .frame(width: 92, alignment: .leading)
            .padding(.vertical, 11)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(events.enumerated()), id: \.element.identity.stableID) { index, event in
                    let isFocused = focusedEvent == event.identity
                    if index > 0, !isFocused, focusedEvent != events[index - 1].identity {
                        Rectangle().fill(DRColor.line).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(eventTitle(event))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DRColor.ink)
                        if let description = eventDescription(event, filter: unitFilter) {
                            Text(description)
                                .font(.system(size: 12))
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                    }
                    .padding(.horizontal, isFocused ? 10 : 0)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isFocused ? DRColor.tint.opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .leading) {
                        if isFocused {
                            Capsule().fill(DRColor.accent).frame(width: 3).padding(.vertical, 7)
                        }
                    }
                    .padding(.vertical, isFocused ? 3 : 0)
                    .accessibilityAddTraits(isFocused ? .isSelected : [])
                }
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(DRColor.line).frame(height: 1) }
    }

    private func reminderPlan(for event: AirlineValidityEvent, today: CivilDate) -> some View {
        let date = event.localDate
        let leads = [7, 1].map { days in
            let lead = date.addingDays(-days)
            return shortDate(lead, today: today) + (lead < today ? "（已过）" : "")
        }.joined(separator: "、")
        return HStack(spacing: 8) {
            Image(systemName: "bell")
                .font(.system(size: 13))
                .foregroundStyle(DRColor.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.isMuted ? "提醒已静音" : "\(shortDate(date, today: today)) · \(event.kind == .redeemableExpiry ? "兑换批次独立提醒" : "同日定级合并提醒")")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                Text(event.isMuted ? "提前 7 天、1 天（\(leads)）的提醒计划已静音，待办仍保留。"
                                    : "提前 7 天、1 天提醒（\(leads)）")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DRColor.tint.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }

    private func eventTitle(_ event: AirlineValidityEvent) -> String {
        if event.kind == .redeemableExpiry { return "可兑换里程到期" }
        return event.hasEvaluationCutoff ? "本期考核截止" : "定级变化"
    }

    private func eventDescription(_ event: AirlineValidityEvent, filter: UnitFilter) -> String? {
        let rolls = [
            filter == .qualifyingSegments ? nil : event.qualifyingMilesRolloff.map { "定级里程 \($0.formattedString)" },
            filter == .qualifyingMiles ? nil : event.qualifyingSegmentsRolloff.map { "定级航段 \($0.decimalValue.formatted()) 段" },
        ].compactMap { $0 }
        if event.kind == .redeemableExpiry {
            return event.redeemableMiles.map { "\($0.formattedString)到期" }
        }
        guard !rolls.isEmpty else { return nil }
        return rolls.joined(separator: "、") + "不再计入"
    }

    private func timeCaption(_ meta: AirlineMetadata) -> String? {
        if meta.sessionNeedsReauth, let stamp = meta.lastRefreshedAt {
            return "上次确认 · \(stamp.prefix(10))"
        }
        if let stamp = meta.calibratedAt {
            return "手动校准 · \(stamp.prefix(10))"
        }
        return meta.lastRefreshedAt.map { "官方刷新 · \($0.prefix(10))" }
    }

    private func accountToday(_ account: AirlineAccountProjection) -> CivilDate {
        account.validityEvents.first.map { store.referenceDate(in: $0.timeZoneIdentifier) } ?? store.referenceDate
    }

    private func shortDate(_ date: CivilDate, today: CivilDate) -> String {
        let yearPrefix = date.year == today.year ? "" : "\(date.year)/"
        return "\(yearPrefix)\(date.month)/\(date.day)"
    }

    private func nearLabel(_ date: CivilDate, today: CivilDate) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let distance = calendar.dateComponents(
            [.day],
            from: DateComponents(year: today.year, month: today.month, day: today.day),
            to: DateComponents(year: date.year, month: date.month, day: date.day)
        ).day
        guard let days = distance, (0...7).contains(days) else { return nil }
        return days == 0 ? "今天" : days == 1 ? "明天" : "\(days) 天后"
    }
}
