import DealRadarCore
import DealRadarMacEngine
import SwiftUI

/// Two-level Airline Member Account Popover with native Liquid Glass chrome, grouped mileage numbers,
/// single-divider metric rows (F4), and aligned validity timeline (D4A, F14).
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
    let onRefresh: ((AirlineAccountProjection) -> Void)?
    let onReauthenticate: ((AirlineAccountProjection) -> Void)?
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
        onRefresh: ((AirlineAccountProjection) -> Void)? = nil,
        onReauthenticate: ((AirlineAccountProjection) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.institutionKey = institutionKey
        _selectedAccountId = State(initialValue: accountId)
        _page = State(initialValue: initialFocus == nil ? .summary : .validity)
        _focusedEvent = State(initialValue: initialFocus)
        self.onOpenInWallet = onOpenInWallet
        self.onEditHolding = onEditHolding
        self.onRefresh = onRefresh
        self.onReauthenticate = onReauthenticate
        self.onClose = onClose
    }

    public var body: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: institutionKey)
        let active = accounts.first(where: { $0.id == selectedAccountId }) ?? accounts.first

        VStack(spacing: 0) {
            if let acc = active {
                headerBar(acc: acc, accounts: accounts)

                if page == .summary {
                    VStack(alignment: .leading, spacing: 12) {
                        summaryBody(acc)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                    summaryFooterBar(acc)
                        .transition(reduceMotion ? .identity : .opacity)
                } else {
                    Picker("到期类别", selection: $unitFilter) {
                        ForEach(UnitFilter.allCases, id: \.self) { unit in
                            Text(unit.rawValue).tag(unit)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("到期类别")
                    .onChange(of: unitFilter) { _, _ in focusedEvent = nil }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 8)

                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                validityBody(acc)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 16)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                        .clipped()
                        .id(acc.id + ".validity")
                        .onAppear {
                            if let focusedEvent {
                                proxy.scrollTo(focusedEvent.localDate, anchor: .center)
                            }
                        }
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }
            } else {
                WorkspaceEmptyStateView(
                    title: "暂无航司会员账户",
                    message: "在卡包中添加航司会籍后，可在此查看里程与到期日程。",
                    systemImage: "airplane"
                )
            }
        }
        .onKeyPress(.escape) {
            guard page == .validity else { return .ignored }
            focusedEvent = nil
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { page = .summary }
            return .handled
        }
    }

    private func headerBar(acc: AirlineAccountProjection, accounts: [AirlineAccountProjection]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if page == .validity {
                    Button {
                        focusedEvent = nil
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { page = .summary }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help("返回账户速览")
                    .accessibilityLabel("返回账户速览")
                } else {
                    IssuerMarkView(issuer: acc.entitlement.issuer, size: 40, cornerRadius: 10)
                }

                VStack(alignment: .leading, spacing: 2) {
                    let meta = acc.entitlement.airlineMetadata
                    if page == .validity {
                        Text("到期明细")
                            .font(DRFont.toolbarTitle)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        Text(acc.entitlement.title)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    } else {
                        let program = meta.programName ?? acc.entitlement.title
                        let heading = meta.eliteTier.map { "\(program) · \($0)" } ?? program
                        Text(heading)
                            .font(DRFont.toolbarTitle)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)

                        if let tierExpiry = meta.tierExpiresAt {
                            Text("会籍有效至 \(String(tierExpiry.year))年\(tierExpiry.month)月\(tierExpiry.day)日")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if page == .summary, let caption = timeCaption(acc.entitlement.airlineMetadata) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(acc.entitlement.airlineMetadata.sessionNeedsReauth ? DRColor.gold : DRColor.good)
                            .frame(width: 6, height: 6)
                        Text(caption)
                            .font(DRFont.captionStrong)
                            .foregroundStyle(acc.entitlement.airlineMetadata.sessionNeedsReauth ? DRColor.gold : DRColor.good)
                            .monospacedDigit()
                    }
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
                            .font(DRFont.caption.weight(on ? .semibold : .regular))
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
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Level 1: Summary

    @ViewBuilder
    private func summaryBody(_ acc: AirlineAccountProjection) -> some View {
        let meta = acc.entitlement.airlineMetadata
        let isStale = meta.sessionNeedsReauth

        if isStale {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DRColor.gold)
                VStack(alignment: .leading, spacing: 2) {
                    Text("官方登录已失效 · 当前为历史快照")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.gold)
                    Text("到期预测已暂停，重新登录后恢复自动核对。")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("重新登录…") {
                    triggerReauth(acc)
                }
                .buttonStyle(.drFlatChipAccent)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(11)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.gold.opacity(0.25), lineWidth: 0.75)
            }
        } else if meta.redeemableBatchesPendingVerification {
            Label("可兑换里程已校准，批次仍待核实", systemImage: "info.circle")
                .font(DRFont.caption)
                .foregroundStyle(DRColor.dim)
        }

        let today = accountToday(acc)
        let upcoming = acc.validityEvents.filter { $0.localDate >= today }
        let mileageBalance = acc.entitlement.logs.contains { $0.deletedAt == nil && $0.unit == .miles }
            ? acc.redeemableBalance.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2))) : "未刷新"
        let qualifyingMilesText = meta.qualifyingMiles.map {
            $0.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
        } ?? "未刷新"
        let qualifyingSegmentsText = meta.qualifyingSegments.map {
            $0.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
        } ?? "未刷新"
        VStack(spacing: 0) {
            metricSummaryRow(.redeemable, value: mileageBalance,
                             nextEvent: upcoming.first(where: UnitFilter.redeemable.includes), today: today)
            metricSummaryRow(.qualifyingMiles, value: qualifyingMilesText,
                             nextEvent: upcoming.first(where: UnitFilter.qualifyingMiles.includes), today: today)
            metricSummaryRow(.qualifyingSegments, value: qualifyingSegmentsText,
                             nextEvent: upcoming.first(where: UnitFilter.qualifyingSegments.includes), today: today)
        }
        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DRColor.line, lineWidth: 0.5)
                .allowsHitTesting(false)
        }

        if showCalibration {
            VStack(alignment: .leading, spacing: 8) {
                Text("校准可兑换里程余额")
                    .font(DRFont.footnoteStrong)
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.danger)
                }
            }
            .padding(12)
            .drElevatedCard(cornerRadius: 12)
        }

        Button {
            openValidity(.all)
        } label: {
            HStack {
                Text("查看全部到期明细")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
            }
            .font(DRFont.bodyStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func metricSummaryRow(_ filter: UnitFilter, value: String, nextEvent: AirlineValidityEvent?, today: CivilDate) -> some View {
        Button { openValidity(filter) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(filter.rawValue)
                        .font(DRFont.calloutStrong)
                        .foregroundStyle(DRColor.ink)
                    metricSubtitleView(filter: filter, nextEvent: nextEvent, today: today)
                }
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: 16, weight: .bold).monospacedDigit())
                    .foregroundStyle(DRColor.ink)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.right")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(hoveredMetric == filter ? DRColor.hover : .clear)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if !hidesDivider(before: filter) {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering in
            if hovering {
                hoveredMetric = filter
            } else if hoveredMetric == filter {
                hoveredMetric = nil
            }
        }
    }

    @ViewBuilder
    private func metricSubtitleView(filter: UnitFilter, nextEvent: AirlineValidityEvent?, today: CivilDate) -> some View {
        if let event = nextEvent {
            if filter == .redeemable {
                let amount = event.redeemableMiles.map {
                    $0.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
                }
                if let days = dayDistance(from: today, to: event.localDate), (0...30).contains(days) {
                    let prefix = days == 0 ? "今天" : "\(days) 天后"
                    let text = amount.map { "\(prefix) · \($0) 里程到期" } ?? "\(prefix) · 里程到期"
                    Text(text)
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.gold)
                        .monospacedDigit()
                } else {
                    let d = event.localDate
                    let text = amount.map { "\(d.month)月\(d.day)日 · \($0) 里程到期" } ?? "\(d.month)月\(d.day)日 · 里程到期"
                    Text(text)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            } else {
                let d = event.localDate
                if event.hasEvaluationCutoff {
                    Text("\(d.month)月\(d.day)日 本期考核截止")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                } else {
                    let description = eventDescription(event, filter: filter) ?? eventTitle(event)
                    Text("\(d.month)月\(d.day)日 · \(description)")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
        } else {
            Text(filter == .redeemable ? "暂无已核实批次" : "暂无已核实有效期")
                .font(DRFont.caption)
                .foregroundStyle(DRColor.dim)
        }
    }

    private func triggerReauth(_ acc: AirlineAccountProjection) {
        if let onReauthenticate {
            onReauthenticate(acc)
        } else if let holding = acc.holding, let onEditHolding {
            onEditHolding(holding)
        } else {
            onOpenInWallet(acc.entitlement.id)
        }
    }

    // F4: Always hide divider before the first row (.redeemable) to eliminate double top borders.
    private func hidesDivider(before filter: UnitFilter) -> Bool {
        filter == .redeemable
            || hoveredMetric == filter
            || (hoveredMetric == .redeemable && filter == .qualifyingMiles)
            || (hoveredMetric == .qualifyingMiles && filter == .qualifyingSegments)
    }

    private func openValidity(_ filter: UnitFilter) {
        unitFilter = filter
        focusedEvent = nil
        hoveredMetric = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { page = .validity }
    }

    private func summaryFooterBar(_ acc: AirlineAccountProjection) -> some View {
        let isRefreshing = store.isAirlineRefreshing(acc.id)
        let hasCred = store.hasSavedAirlineCredential(acc.id)
        let isStale = acc.entitlement.airlineMetadata.sessionNeedsReauth
        return HStack(spacing: 8) {
            if let holding = acc.holding, let onEditHolding {
                Button("账户资料") { onEditHolding(holding) }
                    .buttonStyle(.drCompactNeutral)
            } else {
                Button("在卡包打开") { onOpenInWallet(acc.entitlement.id) }
                    .buttonStyle(.drCompactNeutral)
            }

            Button("手动校准") {
                calibrationInput = NSDecimalNumber(decimal: acc.redeemableBalance.decimalValue).stringValue
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { showCalibration.toggle() }
            }
            .buttonStyle(.drCompactNeutral)

            Spacer()

            if isRefreshing {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text("同步中…")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
            } else if hasCred && !isStale, let onRefresh {
                if onReauthenticate != nil {
                    Button {
                        triggerReauth(acc)
                    } label: {
                        Image(systemName: "key.horizontal")
                    }
                    .buttonStyle(.drCompactNeutral)
                    .help("重新登录官网")
                    .accessibilityLabel("重新登录官网")
                }
                Button("立即刷新") {
                    onRefresh(acc)
                }
                .buttonStyle(.drCompactPrimary)
            } else if onReauthenticate != nil {
                Button(isStale ? "重新登录…" : "官网登录…") {
                    triggerReauth(acc)
                }
                .buttonStyle(.drCompactPrimary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 14)
    }

    // MARK: - Level 2: Year-Grouped 2-Column Validity Timeline

    @ViewBuilder
    private func validityBody(_ acc: AirlineAccountProjection) -> some View {
        let meta = acc.entitlement.airlineMetadata

        if meta.sessionNeedsReauth {
            HStack(spacing: 10) {
                Text("官方登录已失效。重新核实前不显示到期预测，也不新增提醒。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.gold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("重新登录…") {
                    triggerReauth(acc)
                }
                .buttonStyle(.drFlatChipAccent)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(12)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            let today = accountToday(acc)
            let filtered = acc.validityEvents.filter(unitFilter.includes)
            if filtered.isEmpty {
                let batchUnverified = meta.redeemableBatchesPendingVerification && unitFilter == .redeemable
                Text(batchUnverified ? "可兑换里程已校准，批次仍待核实。" : "当前类别暂无已核实的到期事件。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                let byYear = Dictionary(grouping: filtered, by: { $0.localDate.year })
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(byYear.keys.sorted(), id: \.self) { year in
                        let byDate = Dictionary(grouping: byYear[year] ?? [], by: \.localDate)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(String(year))年")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                                .padding(.bottom, 7)
                            ForEach(byDate.keys.sorted(), id: \.self) { date in
                                validityDateRow(date, events: byDate[date] ?? [], metadata: meta, today: today)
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
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
            }
        }

        if (unitFilter == .all || unitFilter == .redeemable),
           let preset = AirlineMileageCatalog.preset(for: acc.entitlement.issuer) {
            let isRolling = preset.expiryPolicy == .rollingActivity
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("到期规则")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    Text(preset.expiryPolicyBadgeText)
                        .font(DRFont.micro.weight(.semibold))
                        .foregroundStyle(isRolling ? DRColor.good : DRColor.dim)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isRolling ? DRColor.good.opacity(0.12) : DRColor.line.opacity(0.65)),
                            in: Capsule()
                        )
                    Spacer(minLength: 0)
                }
                Text(preset.keepAliveTip)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 11)
        }
    }

    private func validityDateRow(_ date: CivilDate, events: [AirlineValidityEvent], metadata: AirlineMetadata, today: CivilDate) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(date.month)月\(date.day)日")
                    .font(DRFont.calloutStrong)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                if let near = nearLabel(date, today: today) {
                    Text(near)
                        .font(DRFont.micro.weight(.semibold))
                        .foregroundStyle(DRColor.gold)
                }
            }
            .frame(width: 88, alignment: .leading)
            .padding(.vertical, 10)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(events.enumerated()), id: \.element.identity.stableID) { index, event in
                    let isFocused = focusedEvent == event.identity
                    if index > 0, !isFocused, focusedEvent != events[index - 1].identity {
                        Rectangle().fill(DRColor.line).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(eventTitle(event))
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                        if let description = eventDescription(event, filter: unitFilter, metadata: metadata) {
                            Text(description)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                    }
                    // Uniform padding across all rows prevents focused baseline shift relative to the date column.
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        if isFocused {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(DRColor.tint.opacity(0.72))
                                .padding(.vertical, 3)
                        }
                    }
                    .overlay(alignment: .leading) {
                        if isFocused {
                            Capsule()
                                .fill(DRColor.accent)
                                .frame(width: 3)
                                .padding(.leading, 3)
                                .padding(.vertical, 9)
                        }
                    }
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
                .font(DRFont.callout)
                .foregroundStyle(DRColor.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.isMuted ? "提醒已静音" : "\(shortDate(date, today: today)) · \(event.kind == .redeemableExpiry ? "兑换批次独立提醒" : "同日定级合并提醒")")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.ink)
                Text(event.isMuted ? "提前 7 天、1 天（\(leads)）的提醒计划已静音，待办仍保留。"
                                    : "提前 7 天、1 天提醒（\(leads)）")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DRColor.tint.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func eventTitle(_ event: AirlineValidityEvent) -> String {
        if event.kind == .redeemableExpiry {
            return event.isRollingActivityExpiry ? "滚动保活截止日" : "可兑换里程到期"
        }
        return event.hasEvaluationCutoff ? "本期考核截止" : "定级变化"
    }

    private func eventDescription(_ event: AirlineValidityEvent, filter: UnitFilter, metadata: AirlineMetadata? = nil) -> String? {
        if event.kind == .redeemableExpiry {
            if let hint = event.rollingKeepAliveHint {
                if let miles = event.redeemableMiles {
                    return "\(formattedGroupedQuantity(miles)) · \(hint)"
                }
                return hint
            }
            return event.redeemableMiles.map { "\(formattedGroupedQuantity($0))到期" }
        }
        let rolls = [
            filter == .qualifyingSegments ? nil : event.qualifyingMilesRolloff.map { "定级里程 \(formattedGroupedQuantity($0))" },
            filter == .qualifyingMiles ? nil : event.qualifyingSegmentsRolloff.map { "定级航段 \(formattedSegments($0))" },
        ].compactMap { $0 }
        if !rolls.isEmpty {
            return rolls.joined(separator: "、") + "不再计入"
        }
        if event.hasEvaluationCutoff, let metadata {
            let progress = [
                filter == .qualifyingSegments ? nil : metadata.qualifyingMiles.map { formattedGroupedQuantity($0) },
                filter == .qualifyingMiles ? nil : metadata.qualifyingSegments.map { formattedSegments($0) },
            ].compactMap { $0 }
            if !progress.isEmpty {
                return "已累计 " + progress.joined(separator: " · ")
            }
        }
        return nil
    }

    private func timeCaption(_ meta: AirlineMetadata) -> String? {
        let tz = meta.accountTimeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        if meta.sessionNeedsReauth, let stamp = meta.lastRefreshedAt {
            return "上次确认 \(shortStamp(stamp, timeZone: tz))"
        }
        if let stamp = meta.calibratedAt {
            return "手动校准 \(shortStamp(stamp, timeZone: tz))"
        }
        return meta.lastRefreshedAt.map { "官方刷新 \(shortStamp($0, timeZone: tz))" }
    }

    private func shortStamp(_ iso: String, timeZone: TimeZone) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = DRCalendar.gregorian.dateComponents(in: timeZone, from: date)
            if let h = comps.hour, let m = comps.minute {
                return String(format: "%02d:%02d", h, m)
            }
        }
        if iso.count >= 16 {
            let start = iso.index(iso.startIndex, offsetBy: 11)
            let end = iso.index(iso.startIndex, offsetBy: 16)
            return String(iso[start..<end])
        }
        return String(iso.prefix(10))
    }

    private func accountToday(_ account: AirlineAccountProjection) -> CivilDate {
        account.validityEvents.first.map { store.referenceDate(in: $0.timeZoneIdentifier) } ?? store.referenceDate
    }

    private func shortDate(_ date: CivilDate, today: CivilDate) -> String {
        let yearPrefix = date.year == today.year ? "" : "\(date.year)年"
        return "\(yearPrefix)\(date.month)月\(date.day)日"
    }

    private func dayDistance(from start: CivilDate, to end: CivilDate) -> Int? {
        DRCalendar.dayDistance(from: start, to: end)
    }

    private func nearLabel(_ date: CivilDate, today: CivilDate) -> String? {
        guard let days = dayDistance(from: today, to: date), (0...7).contains(days) else { return nil }
        return days == 0 ? "今天" : days == 1 ? "明天" : "\(days) 天后"
    }
}
