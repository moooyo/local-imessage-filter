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
    let initialFocus: AirlineEventIdentity?
    let onOpenInWallet: (String) -> Void
    let onEditHolding: ((HoldingRecord) -> Void)?

    @State private var page: Page = .summary
    @State private var selectedAccountId: String?
    @State private var unitFilter: UnitFilter = .all
    @State private var showCalibration = false
    @State private var calibrationInput = ""
    @State private var errorMessage: String?

    public init(
        store: WorkspaceStore,
        institutionKey: String?,
        accountId: String? = nil,
        initialFocus: AirlineEventIdentity? = nil,
        onOpenInWallet: @escaping (String) -> Void,
        onEditHolding: ((HoldingRecord) -> Void)? = nil
    ) {
        self.store = store
        self.institutionKey = institutionKey
        self.initialFocus = initialFocus
        _selectedAccountId = State(initialValue: accountId)
        _page = State(initialValue: initialFocus == nil ? .summary : .validity)
        _unitFilter = State(initialValue: initialFocus?.kind == .redeemableExpiry ? .redeemable : .all)
        self.onOpenInWallet = onOpenInWallet
        self.onEditHolding = onEditHolding
    }

    public var body: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: institutionKey)
        let active = accounts.first(where: { $0.id == selectedAccountId }) ?? accounts.first

        VStack(spacing: 0) {
            if let acc = active {
                headerBar(acc: acc, accounts: accounts)

                Rectangle().fill(DRColor.line).frame(height: 1)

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
        .background(DRColor.paper)
    }

    private func headerBar(acc: AirlineAccountProjection, accounts: [AirlineAccountProjection]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if page == .validity {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) { page = .summary }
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

                    let tier = acc.entitlement.airlineMetadata.eliteTier ?? "会员"
                    let tierExp = acc.entitlement.airlineMetadata.tierExpiresAt?.isoString ?? "未记录"
                    Text(page == .validity ? acc.entitlement.title : "\(tier) · 有效至 \(tierExp)")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Spacer()
            }

            if accounts.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(accounts) { item in
                            let on = item.id == acc.id
                            Button(item.holding?.name ?? item.entitlement.title) {
                                selectedAccountId = item.id
                                showCalibration = false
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

        let redeemableNext = acc.validityEvents.first { $0.kind == .redeemableExpiry }
        let qualMilesNext = acc.validityEvents.first(where: UnitFilter.qualifyingMiles.includes)
        let qualSegNext = acc.validityEvents.first(where: UnitFilter.qualifyingSegments.includes)

        VStack(spacing: 6) {
            metricSummaryRow(
                title: "可兑换里程",
                value: acc.redeemableBalance.formattedString,
                nextEvent: isStale ? nil : redeemableNext
            ) {
                unitFilter = .redeemable
                withAnimation(.easeInOut(duration: 0.14)) { page = .validity }
            }

            metricSummaryRow(
                title: "定级里程",
                value: meta.qualifyingMiles?.formattedString ?? "未记录",
                nextEvent: isStale ? nil : qualMilesNext
            ) {
                unitFilter = .qualifyingMiles
                withAnimation(.easeInOut(duration: 0.14)) { page = .validity }
            }

            metricSummaryRow(
                title: "定级航段",
                value: meta.qualifyingSegments.map { "\($0.decimalValue.formatted()) 段" } ?? "未记录",
                nextEvent: isStale ? nil : qualSegNext
            ) {
                unitFilter = .qualifyingSegments
                withAnimation(.easeInOut(duration: 0.14)) { page = .validity }
            }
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
            unitFilter = .all
            withAnimation(.easeInOut(duration: 0.14)) { page = .validity }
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

    private func metricSummaryRow(
        title: String,
        value: String,
        nextEvent: AirlineValidityEvent?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                    if let ev = nextEvent {
                        HStack(spacing: 5) {
                            Text("最近 \(ev.localDate.isoString)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                            if let days = daysUntil(ev.localDate), (0...30).contains(days) {
                                SemanticTag("\(days) 天后", tone: .warning)
                            }
                        }
                    } else {
                        Text("暂无已核实近期到期")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Spacer()
                Text(value)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                withAnimation(.easeInOut(duration: 0.14)) { showCalibration.toggle() }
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
        let isStale = acc.entitlement.airlineMetadata.sessionNeedsReauth

        Picker("维度", selection: $unitFilter) {
            ForEach(UnitFilter.allCases) { f in
                Text(f.rawValue).tag(f)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)

        if isStale {
            Text("官方登录已失效，到期时间线已暂停展示，避免基于陈旧快照产生误判。")
                .font(.system(size: 12.5))
                .foregroundStyle(DRColor.gold)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            let filtered = acc.validityEvents.filter(unitFilter.includes)
            if filtered.isEmpty {
                Text("当前维度下暂无已核实的到期事件。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                let byYear = Dictionary(grouping: filtered, by: { $0.localDate.year })
                ForEach(byYear.keys.sorted(), id: \.self) { year in
                    Text("\(String(year)) 年")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .padding(.top, 4)

                    let yearEvents = byYear[year] ?? []
                    let byDate = Dictionary(grouping: yearEvents, by: \.localDate)
                    ForEach(byDate.keys.sorted(), id: \.self) { date in
                        let dayList = byDate[date] ?? []

                        HStack(alignment: .top, spacing: 12) {
                            // Left 92pt Date + Countdown Column
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "%02d/%02d", date.month, date.day))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(DRColor.ink)
                                    .monospacedDigit()
                                if let days = daysUntil(date), (0...30).contains(days) {
                                    Text("\(days) 天后")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DRColor.gold)
                                }
                            }
                            .frame(width: 82, alignment: .leading)

                            // Right Event Column
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(dayList, id: \.identity.stableID) { ev in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ev.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(DRColor.ink)
                                        Text(ev.detailSummary)
                                            .font(.system(size: 12))
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(initialFocus == ev.identity ? DRColor.accent : .clear, lineWidth: 1.5)
                                    )
                                }
                            }
                        }
                    }
                }

                // Reminder plan summary (`.vPlan`)
                if let first = filtered.first {
                    HStack(spacing: 8) {
                        Image(systemName: "bell")
                            .font(.system(size: 13))
                            .foregroundStyle(DRColor.accent)
                        Text(acc.entitlement.muted
                             ? "提醒已静音（7 天内待办仍保留）"
                             : "自动提醒：\(first.localDate.month)/\(first.localDate.day) 提前 7 天、1 天提醒")
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.ink)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DRColor.tint.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 6)
                }

                Text("定级考核截止不等同于会员等级失效；当前会员等级有效至 \(acc.entitlement.airlineMetadata.tierExpiresAt?.isoString ?? "未记录")。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DRColor.dim)
                    .padding(.top, 4)
            }
        }
    }

    private func daysUntil(_ date: CivilDate) -> Int? {
        let today = store.referenceDate
        return Calendar(identifier: .gregorian).dateComponents(
            [.day],
            from: DateComponents(year: today.year, month: today.month, day: today.day),
            to: DateComponents(year: date.year, month: date.month, day: date.day)
        ).day
    }
}
