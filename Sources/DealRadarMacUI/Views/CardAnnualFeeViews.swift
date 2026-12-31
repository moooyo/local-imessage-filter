import DealRadarCore
import SwiftUI

// MARK: - Structured Annual Fee Form State

public struct CardAnnualFeeFormState: Equatable {
    public enum Mode: String, CaseIterable, Identifiable {
        case unset
        case free
        case charged

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .unset: return "未设置"
            case .free: return "免年费"
            case .charged: return "有年费"
            }
        }
    }

    public enum WaiverOption: String, CaseIterable, Identifiable {
        case none
        case spendCount
        case spendAmount
        case points
        case assetBalance
        case rigid
        case custom

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .none: return "暂不填写"
            case .spendCount: return AnnualFeeWaiverKind.spendCount.displayTitle
            case .spendAmount: return AnnualFeeWaiverKind.spendAmount.displayTitle
            case .points: return AnnualFeeWaiverKind.points.displayTitle
            case .assetBalance: return AnnualFeeWaiverKind.assetBalance.displayTitle
            case .rigid: return AnnualFeeWaiverKind.rigid.displayTitle
            case .custom: return AnnualFeeWaiverKind.custom.displayTitle
            }
        }

        public var waiverKind: AnnualFeeWaiverKind? {
            switch self {
            case .none: return nil
            case .spendCount: return .spendCount
            case .spendAmount: return .spendAmount
            case .points: return .points
            case .assetBalance: return .assetBalance
            case .rigid: return .rigid
            case .custom: return .custom
            }
        }

        public init(kind: AnnualFeeWaiverKind?) {
            switch kind {
            case nil: self = .none
            case .spendCount: self = .spendCount
            case .spendAmount: self = .spendAmount
            case .points: self = .points
            case .assetBalance: self = .assetBalance
            case .rigid: self = .rigid
            case .custom: self = .custom
            }
        }
    }

    public var mode: Mode = .unset
    public var currency: AnnualFeeCurrency = .cny
    public var amountText: String = ""
    public var waiverOption: WaiverOption = .none
    public var waiverTargetText: String = ""
    public var waiverCurrency: AnnualFeeCurrency = .cny
    public var waiverNote: String = ""
    public var hasBillingDate: Bool = false
    public var billingDateValue: Date
    public var isWaivedForCurrentCycle: Bool = false
    public var reminderMuted: Bool = false

    private let originalAnchorDate: CivilDate?
    private let initialDisplayedCivilDate: CivilDate?

    public init(from fee: CardAnnualFee? = nil, referenceDate: CivilDate) {
        let defaultPickerDate = Self.date(from: referenceDate)
        guard let fee else {
            self.billingDateValue = defaultPickerDate
            self.originalAnchorDate = nil
            self.initialDisplayedCivilDate = nil
            return
        }
        switch fee.policy {
        case .free:
            self.mode = .free
            self.currency = fee.currency
            self.billingDateValue = defaultPickerDate
            self.originalAnchorDate = nil
            self.initialDisplayedCivilDate = nil
        case .charged:
            self.mode = .charged
            self.currency = fee.currency
            if let minor = fee.amountMinorUnits, minor > 0 {
                let dec = Decimal(minor) / Decimal(ScaledQuantity.scaleFactor)
                self.amountText = NSDecimalNumber(decimal: dec).stringValue
            }
            self.waiverOption = WaiverOption(kind: fee.waiver?.kind)
            if let target = fee.waiver?.targetMinorUnits, target > 0 {
                let dec = Decimal(target) / Decimal(ScaledQuantity.scaleFactor)
                self.waiverTargetText = NSDecimalNumber(decimal: dec).stringValue
            }
            self.waiverCurrency = fee.waiver?.currency ?? fee.currency
            self.waiverNote = fee.waiver?.note ?? ""
            if let effectiveDue = fee.nextBillingDate(asOf: referenceDate) {
                self.hasBillingDate = true
                self.billingDateValue = Self.date(from: effectiveDue)
                self.originalAnchorDate = fee.billingDate
                self.initialDisplayedCivilDate = effectiveDue
            } else {
                self.hasBillingDate = false
                self.billingDateValue = defaultPickerDate
                self.originalAnchorDate = nil
                self.initialDisplayedCivilDate = nil
            }
            self.isWaivedForCurrentCycle = fee.isWaivedForCurrentCycle(asOf: referenceDate)
            self.reminderMuted = fee.reminderMuted
        }
    }

    public func previewNextBillingDate(asOf referenceDate: CivilDate) -> CivilDate? {
        guard mode == .charged, hasBillingDate else { return nil }
        let picked = Self.civilDate(from: billingDateValue)
        let anchor: CivilDate
        if let initial = initialDisplayedCivilDate, picked == initial, let orig = originalAnchorDate {
            anchor = orig
        } else {
            anchor = picked
        }
        let temp = CardAnnualFee(policy: .charged, billingDate: anchor)
        return temp.nextBillingDate(asOf: referenceDate)
    }

    public struct ValidationError: Error, LocalizedError, Equatable, Sendable {
        public let message: String
        public var errorDescription: String? { message }
        public init(_ message: String) { self.message = message }
    }

    public func build(asOf referenceDate: CivilDate) -> Result<CardAnnualFee?, ValidationError> {
        switch mode {
        case .unset:
            return .success(nil)
        case .free:
            return .success(CardAnnualFee(policy: .free, currency: currency))
        case .charged:
            let cleanedAmount = amountText
                .replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let amount = Double(cleanedAmount), amount.isFinite, amount > 0,
                  amount < Double(Int64.max) / Double(ScaledQuantity.scaleFactor) else {
                return .failure(ValidationError("请输入大于 0 的年费金额。"))
            }
            let amountMinor = Int64((amount * Double(ScaledQuantity.scaleFactor)).rounded())

            var waiverRule: AnnualFeeWaiverRule?
            if let kind = waiverOption.waiverKind {
                let cleanedNote = waiverNote.trimmingCharacters(in: .whitespacesAndNewlines)
                if kind.requiresTargetValue {
                    let cleanedTarget = waiverTargetText
                        .replacingOccurrences(of: ",", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let target = Double(cleanedTarget), target.isFinite, target > 0,
                          target < Double(Int64.max) / Double(ScaledQuantity.scaleFactor) else {
                        return .failure(ValidationError("请填写有效的年费减免达标数值。"))
                    }
                    let targetMinor = Int64((target * Double(ScaledQuantity.scaleFactor)).rounded())
                    waiverRule = AnnualFeeWaiverRule(
                        kind: kind,
                        targetMinorUnits: targetMinor,
                        currency: kind.usesCurrency ? waiverCurrency : nil,
                        note: cleanedNote.isEmpty ? nil : cleanedNote
                    )
                } else if kind == .custom {
                    guard !cleanedNote.isEmpty else {
                        return .failure(ValidationError("请填写自定义年费减免条件。"))
                    }
                    waiverRule = AnnualFeeWaiverRule(kind: .custom, note: cleanedNote)
                } else {
                    waiverRule = AnnualFeeWaiverRule(kind: .rigid, note: cleanedNote.isEmpty ? nil : cleanedNote)
                }
            }

            let resolvedAnchor: CivilDate?
            if hasBillingDate {
                let picked = Self.civilDate(from: billingDateValue)
                if let initial = initialDisplayedCivilDate, picked == initial, let orig = originalAnchorDate {
                    resolvedAnchor = orig
                } else {
                    resolvedAnchor = picked
                }
            } else {
                resolvedAnchor = nil
            }

            var fee = CardAnnualFee(
                policy: .charged,
                amountMinorUnits: amountMinor,
                currency: currency,
                waiver: waiverRule,
                billingDate: resolvedAnchor,
                reminderMuted: reminderMuted
            )
            fee.setWaivedForCurrentCycle(isWaivedForCurrentCycle, asOf: referenceDate)
            return .success(fee)
        }
    }

    private static func date(from civil: CivilDate) -> Date {
        var comps = DateComponents()
        comps.year = civil.year
        comps.month = civil.month
        comps.day = civil.day
        comps.hour = 12
        return DRCalendar.gregorian.date(from: comps) ?? Date()
    }

    private static func civilDate(from date: Date) -> CivilDate {
        let c = DRCalendar.gregorian.dateComponents(in: .current, from: date)
        return CivilDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1)
    }
}

// MARK: - Structured Annual Fee Form Section (Shared by Editor & Manual Create)

struct CardAnnualFeeFormSection: View {
    @Binding var state: CardAnnualFeeFormState
    let referenceDate: CivilDate
    var labelWidth: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            formRow("年费") {
                Picker("年费类型", selection: $state.mode) {
                    ForEach(CardAnnualFeeFormState.Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if state.mode == .charged {
                formRow("年费金额") {
                    HStack(spacing: 8) {
                        Picker("币种", selection: $state.currency) {
                            ForEach(AnnualFeeCurrency.allCases, id: \.self) { cur in
                                Text(cur.displayName).tag(cur)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 108)

                        TextField("年费金额", text: $state.amountText, prompt: Text("如 3600"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                    }
                }

                formRow("减免条件") {
                    Picker("减免条件", selection: $state.waiverOption) {
                        ForEach(CardAnnualFeeFormState.WaiverOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .labelsHidden()
                }

                if let kind = state.waiverOption.waiverKind {
                    if kind.requiresTargetValue {
                        formRow(targetFieldLabel(for: kind)) {
                            HStack(spacing: 8) {
                                if kind.usesCurrency {
                                    Picker("达标币种", selection: $state.waiverCurrency) {
                                        ForEach(AnnualFeeCurrency.allCases, id: \.self) { cur in
                                            Text(cur.displayName).tag(cur)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 108)
                                }
                                TextField(
                                    targetFieldLabel(for: kind),
                                    text: $state.waiverTargetText,
                                    prompt: Text(targetPlaceholder(for: kind))
                                )
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                                if let unit = targetUnitSuffix(for: kind) {
                                    Text(unit)
                                        .font(DRFont.callout)
                                        .foregroundStyle(DRColor.dim)
                                }
                            }
                        }
                    }

                    formRow(kind == .custom ? "条件内容" : "补充说明") {
                        TextField(
                            kind == .custom ? "条件内容" : "补充说明",
                            text: $state.waiverNote,
                            prompt: Text(notePlaceholder(for: kind))
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    }
                }

                formRow("下次收取日") {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $state.hasBillingDate)
                            .labelsHidden()
                            .toggleStyle(.drGreenSwitch)
                        if state.hasBillingDate {
                            DatePicker(
                                "下次收取日",
                                selection: $state.billingDateValue,
                                displayedComponents: .date
                            )
                            .labelsHidden()
                            .datePickerStyle(.compact)
                        } else {
                            Text("未设置具体日期")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                        }
                    }
                }

                if state.hasBillingDate {
                    let effectiveDue = state.previewNextBillingDate(asOf: referenceDate)
                    let hintText: String = effectiveDue.map {
                        "当前轮次：\(formatChineseBillingDate($0)) · 过收取日自动翻年并重置"
                    } ?? "过收取日后自动翻年并重置本轮免年费状态"
                    HStack(spacing: 0) {
                        Spacer().frame(width: labelWidth + 12)
                        Text(verbatim: hintText)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                formRow("当前轮次") {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $state.isWaivedForCurrentCycle)
                            .labelsHidden()
                            .toggleStyle(.drGreenSwitch)
                        Text(state.isWaivedForCurrentCycle ? "本轮已免年费" : "本轮未免年费")
                            .font(DRFont.callout)
                            .foregroundStyle(state.isWaivedForCurrentCycle ? DRColor.good : DRColor.ink)
                    }
                }

                if state.hasBillingDate {
                    formRow("到期提醒") {
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { !state.reminderMuted },
                                set: { state.reminderMuted = !$0 }
                            ))
                            .labelsHidden()
                            .toggleStyle(.drGreenSwitch)
                            Text(!state.reminderMuted ? "收取前 7 天、1 天提醒（已免自动静默）" : "已关闭系统通知")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                        }
                    }
                }
            }
        }
        .onChange(of: state.currency) { oldValue, newValue in
            if state.waiverCurrency == oldValue {
                state.waiverCurrency = newValue
            }
        }
    }

    private func formRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: labelWidth, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func targetFieldLabel(for kind: AnnualFeeWaiverKind) -> String {
        switch kind {
        case .spendCount: return "达标笔数"
        case .spendAmount: return "达标金额"
        case .points: return "抵扣积分"
        case .assetBalance: return "达标资产"
        case .rigid, .custom: return "条件"
        }
    }

    private func targetPlaceholder(for kind: AnnualFeeWaiverKind) -> String {
        switch kind {
        case .spendCount: return "如 6"
        case .spendAmount: return "如 180000"
        case .points: return "如 100000"
        case .assetBalance: return "如 500000"
        case .rigid, .custom: return ""
        }
    }

    private func targetUnitSuffix(for kind: AnnualFeeWaiverKind) -> String? {
        switch kind {
        case .spendCount: return "笔"
        case .points: return "积分"
        case .spendAmount, .assetBalance, .rigid, .custom: return nil
        }
    }

    private func notePlaceholder(for kind: AnnualFeeWaiverKind) -> String {
        switch kind {
        case .custom: return "必填，如：消费满 18 万或 10 万积分抵扣"
        case .rigid: return "选填，如：不可减免 / 附赠权益抵扣"
        default: return "选填，如：主附卡合计 / 首年免"
        }
    }
}

// MARK: - Wallet Card List Compact Annual Fee Strip

/// Compact structured annual fee strip shown directly inside a bank card group in Wallet `按卡片 / 账户`.
public struct CardAnnualFeeStripView: View {
    let holding: HoldingRecord
    let fee: CardAnnualFee
    let store: WorkspaceStore
    let isSelected: Bool
    let onSelect: () -> Void
    let onEditHolding: (HoldingRecord) -> Void

    public init(
        holding: HoldingRecord,
        fee: CardAnnualFee,
        store: WorkspaceStore,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onEditHolding: @escaping (HoldingRecord) -> Void
    ) {
        self.holding = holding
        self.fee = fee
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onEditHolding = onEditHolding
    }

    public var body: some View {
        let today = store.referenceDate
        let nextDue = fee.nextBillingDate(asOf: today)
        let isWaived = fee.isWaivedForCurrentCycle(asOf: today)
        let remainingDays = nextDue.flatMap { DRCalendar.dayDistance(from: today, to: $0) }
        let isUrgentUnwaived = !isWaived && (remainingDays.map { $0 >= 0 && $0 <= 30 } ?? false)
        let waiverSummary = fee.formattedWaiverSummary

        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "yensign.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isWaived ? DRColor.good : (isUrgentUnwaived ? DRColor.gold : DRColor.dim))
                .frame(width: 30, height: 30)
                .background(
                    isWaived ? DRColor.mint : (isUrgentUnwaived ? DRColor.sand : DRColor.hover),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("年费 \(fee.formattedAmount)")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)

                    if let nextDue {
                        Text("·")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                        Text(compactBillingDateText(nextDue, today: today, remainingDays: remainingDays, isWaived: isWaived))
                            .font(DRFont.footnote)
                            .foregroundStyle(isUrgentUnwaived ? DRColor.gold : DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    if fee.reminderMuted && nextDue != nil {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 9.5))
                            .foregroundStyle(DRColor.dim)
                    }
                }

                if let waiverSummary, !waiverSummary.isEmpty {
                    Text(waiverSummary)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                        .help(waiverSummary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                do {
                    try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
                } catch {
                    store.showToast(error.localizedDescription)
                }
            } label: {
                HStack(spacing: 3) {
                    if isWaived {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    Text(isWaived ? "本轮已免" : "本轮未免")
                        .font(DRFont.captionStrong)
                }
                .foregroundStyle(isWaived ? DRColor.good : DRColor.gold)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isWaived ? DRColor.mint : DRColor.sand, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(isWaived ? "点击切换为本轮未免年费" : "点击标记本轮已免年费")
            .accessibilityLabel(isWaived ? "本轮已免年费，点击切换" : "本轮未免年费，点击标记已免")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(
            DRRowHoverBackground(
                isSelected: isSelected,
                selectedFill: DRColor.tint,
                hoverFill: DRColor.hover,
                cornerRadius: 12,
                highContrastBorderColor: DRColor.accent.opacity(0.6)
            )
        )
        .onTapGesture { onSelect() }
        .contextMenu {
            Button {
                do {
                    try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
                } catch {
                    store.showToast(error.localizedDescription)
                }
            } label: {
                Label(isWaived ? "标为本轮未免年费" : "标记本轮已免年费", systemImage: isWaived ? "arrow.uturn.backward.circle" : "checkmark.circle")
            }

            if nextDue != nil {
                Button {
                    do {
                        try store.toggleCardAnnualFeeReminderMute(holdingId: holding.id)
                    } catch {
                        store.showToast(error.localizedDescription)
                    }
                } label: {
                    Label(fee.reminderMuted ? "开启年费提醒" : "关闭年费提醒", systemImage: fee.reminderMuted ? "bell" : "bell.slash")
                }
            }

            Divider()

            Button {
                onEditHolding(holding)
            } label: {
                Label("编辑卡片资料…", systemImage: "pencil")
            }
        }
    }

    private func compactBillingDateText(_ due: CivilDate, today: CivilDate, remainingDays: Int?, isWaived: Bool) -> String {
        let dateStr = due.year == today.year
            ? "\(due.month)月\(due.day)日"
            : "\(due.year)年\(due.month)月\(due.day)日"
        if !isWaived, let days = remainingDays, days >= 0, days <= 30 {
            return days == 0 ? "\(dateStr) · 今天" : "\(dateStr) · 剩\(days)天"
        }
        return "\(dateStr)收"
    }
}

// MARK: - Compact Card Master List Row (`1B`: 1 row per card, monthly todos only)

/// Compact master-list row for a single card/account in `卡包 → 我的卡片`.
/// Displays monthly action badges (`待领`, `刷 72%`, `即将清零`, `本月达标`) and suppresses
/// annual-fee noise unless `showAnnualFeeMode` (`查年费`) is active.
public struct WalletCardListRowView: View {
    let group: WalletHoldingGroup
    let holding: HoldingRecord
    let todo: WalletCardTodoSummary
    let store: WorkspaceStore
    let isSelected: Bool
    let showAnnualFeeMode: Bool
    let showRepaymentMode: Bool
    let showIncompleteTasksMode: Bool
    let onSelect: () -> Void
    let onEditHolding: (HoldingRecord) -> Void

    public init(
        group: WalletHoldingGroup,
        holding: HoldingRecord,
        todo: WalletCardTodoSummary,
        store: WorkspaceStore,
        isSelected: Bool,
        showAnnualFeeMode: Bool,
        showRepaymentMode: Bool = false,
        showIncompleteTasksMode: Bool = false,
        onSelect: @escaping () -> Void,
        onEditHolding: @escaping (HoldingRecord) -> Void
    ) {
        self.group = group
        self.holding = holding
        self.todo = todo
        self.store = store
        self.isSelected = isSelected
        self.showAnnualFeeMode = showAnnualFeeMode
        self.showRepaymentMode = showRepaymentMode
        self.showIncompleteTasksMode = showIncompleteTasksMode
        self.onSelect = onSelect
        self.onEditHolding = onEditHolding
    }

    public var body: some View {
        let today = store.referenceDate
        let fee = holding.annualFee
        let nextDue = fee?.nextBillingDate(asOf: today)
        let isWaived = fee?.isWaivedForCurrentCycle(asOf: today) ?? false
        let cycle = holding.billingCycle
        let repayDue = cycle?.currentDueDate(asOf: today)
        let isRepayPaid = cycle?.isPaidForCurrentCycle(asOf: today) ?? false

        HStack(spacing: 10) {
            IssuerMarkView(issuer: holding.institution, size: 30, cornerRadius: 8)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(holding.name)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if let last4 = holding.last4, !last4.isEmpty {
                        Text(verbatim: "··\(last4)")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }

                Text(verbatim: compactSubtitle(nextDue: nextDue, today: today))
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                if showAnnualFeeMode, let fee {
                    Text(verbatim: fee.formattedAmount)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                    if let due = nextDue {
                        let dateStr = due.year == today.year
                            ? "\(due.month)月\(due.day)日"
                            : "\(due.year)年\(due.month)月\(due.day)日"
                        Text(verbatim: "\(dateStr)收")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.gold)
                            .monospacedDigit()
                    }
                } else if showRepaymentMode, let repayDue {
                    let days = DRCalendar.dayDistance(from: today, to: repayDue)
                    Text(verbatim: "\(repayDue.month)月\(repayDue.day)日还")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(isRepayPaid ? DRColor.good : (days <= 5 ? DRColor.gold : DRColor.ink))
                        .monospacedDigit()
                    let sub: String = {
                        if isRepayPaid { return "本期已还 ✓" }
                        if days == 0 { return "今天到期" }
                        return cycle?.autoRepayEnabled == true ? "剩\(days)天 · 自动" : "剩\(days)天"
                    }()
                    Text(verbatim: sub)
                        .font(DRFont.caption)
                        .foregroundStyle(isRepayPaid ? DRColor.good : (days <= 5 ? DRColor.gold : DRColor.dim))
                        .monospacedDigit()
                } else if holding.kind != .card, let firstRow = group.rows.first, !firstRow.displayValue.isEmpty {
                    Text(verbatim: firstRow.displayValue)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(maxWidth: 112, alignment: .trailing)
                } else {
                    let displayedBadges = showIncompleteTasksMode ? todo.incompleteBadges : todo.badges
                    if let firstBadge = displayedBadges.first {
                        todoPill(firstBadge)
                        if displayedBadges.count > 1 {
                            todoPill(displayedBadges[1])
                        }
                    }
                }
            }
            .fixedSize(horizontal: holding.kind == .card, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .modifier(
            DRRowHoverBackground(
                isSelected: isSelected,
                selectedFill: DRColor.tint,
                hoverFill: DRColor.hover,
                cornerRadius: 12,
                highContrastBorderColor: DRColor.accent.opacity(0.6)
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { onSelect() }
        .contextMenu {
            Button {
                onEditHolding(holding)
            } label: {
                Label("编辑卡片资料…", systemImage: "pencil")
            }

            if holding.kind == .card, repayDue != nil {
                Divider()
                Button {
                    do {
                        try store.toggleCardRepaymentPaid(holdingId: holding.id)
                    } catch {
                        store.showToast(error.localizedDescription)
                    }
                } label: {
                    Label(isRepayPaid ? "恢复本期为待还" : "标记本期账单已还清", systemImage: isRepayPaid ? "arrow.uturn.backward.circle" : "checkmark.circle")
                }
            }

            if holding.kind == .card, let fee, fee.policy == .charged {
                Divider()
                Button {
                    do {
                        try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
                    } catch {
                        store.showToast(error.localizedDescription)
                    }
                } label: {
                    Label(isWaived ? "标为本轮未免年费" : "标记本轮已免年费", systemImage: isWaived ? "arrow.uturn.backward.circle" : "checkmark.circle")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("wallet.cardRow.\(holding.id)")
    }

    private func compactSubtitle(nextDue: CivilDate?, today: CivilDate) -> String {
        if showRepaymentMode {
            if let cycle = holding.billingCycle {
                if let due = cycle.observedDueDate, due == cycle.currentDueDate(asOf: today) { return "本期还款日来自银行短信" }
                return cycle.formattedRuleSummary
            }
            return holding.institution
        }
        if showAnnualFeeMode {
            if let waiver = holding.annualFee?.formattedWaiverSummary, !waiver.isEmpty {
                return waiver
            }
            return holding.institution
        }
        if holding.kind != .card {
            return group.subtitle
        }
        var parts: [String] = []
        if let net = holding.network {
            let label: String = switch net {
            case .unionpay: "银联"
            case .visa: "Visa"
            case .mastercard: "Mastercard"
            case .amex: "Amex"
            case .jcb: "JCB"
            }
            parts.append(label)
        }
        if let tier = holding.tier {
            let label: String = switch tier {
            case .classic: "普卡"
            case .gold: "金卡"
            case .platinum: "白金卡"
            case .infinite: "无限 / 钻石"
            }
            parts.append(label)
        }
        if !group.rows.isEmpty {
            parts.append("\(group.rows.count) 项权益")
        }
        return parts.isEmpty ? IssuerRegistry.canonicalName(for: holding.institution) : parts.joined(separator: " · ")
    }

    private func todoPill(_ badge: WalletCardTodoBadge) -> some View {
        let fg: Color
        let bg: Color
        switch badge.tone {
        case .claim:
            fg = DRColor.gold
            bg = DRColor.sand
        case .enroll:
            fg = DRColor.gold
            bg = DRColor.sand
        case .spend:
            fg = DRColor.accent
            bg = DRColor.tint
        case .expiring:
            fg = DRColor.gold
            bg = DRColor.sand
        case .done:
            fg = DRColor.good
            bg = DRColor.mint
        }
        return Text(verbatim: badge.text)
            .font(DRFont.captionStrong)
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(bg, in: Capsule())
            .monospacedDigit()
    }
}

// MARK: - Wallet Card Detail View (Right Editorial Pane — 2A + 3B-P1)

/// Editorial Card Detail surface focused on current-month actions (dual-track `本月可领` +
/// `本月刷卡 → 下月解锁`) and card benefits, with annual fee tucked into a clean native
/// anchored popover (`3B-P1`) beside the card title.
public struct WalletCardDetailView: View {
    let store: WorkspaceStore
    let holdingId: String
    let onEditHolding: (HoldingRecord) -> Void
    let onSelectEntitlement: (String, String) -> Void
    let onOpenProgress: ((String) -> Void)?
    let onOpenTrackedOffer: ((String) -> Void)?

    @Environment(\.isCompactDetail) private var envIsCompact
    @State private var measuredCompact = false
    @State private var showAnnualFeePopover = false
    @State private var showBillingPopover = false
    @State private var errorMessage: String?

    private var isCompact: Bool { envIsCompact || measuredCompact }

    public init(
        store: WorkspaceStore,
        holdingId: String,
        onEditHolding: @escaping (HoldingRecord) -> Void,
        onSelectEntitlement: @escaping (String, String) -> Void,
        onOpenProgress: ((String) -> Void)? = nil,
        onOpenTrackedOffer: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.holdingId = holdingId
        self.onEditHolding = onEditHolding
        self.onSelectEntitlement = onSelectEntitlement
        self.onOpenProgress = onOpenProgress
        self.onOpenTrackedOffer = onOpenTrackedOffer
    }

    public var body: some View {
        let compact = envIsCompact || measuredCompact
        Group {
            if let holding = store.holdings.first(where: { $0.id == holdingId && $0.active }) {
                let today = store.referenceDate
                let fee = holding.annualFee
                let linkedGroup = store.walletCardGroups(statusFilter: .current, institutionKey: nil)
                    .first(where: { $0.holding?.id == holding.id })
                let allRows = linkedGroup?.rows ?? []
                let notices = linkedGroup?.spendNotices ?? []
                let todo = store.walletCardTodoSummary(for: holding.id, linkedRows: allRows)
                let regularRows = allRows.filter { $0.entitlement.state != .claimable }

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Top Card Identity Header + Repayment & Annual Fee Capsules (3B-P1 Native Popovers)
                        let headerIdentity = RecordIdentityHeaderView(
                            issuer: "\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")",
                            subtitle: cardSpecsSubtitle(holding),
                            onTapIssuer: {
                                store.openInstitution(IssuerRegistry.canonicalKey(for: holding.institution))
                            },
                            leading: {
                                IssuerMarkView(issuer: holding.institution, size: 40, cornerRadius: 10)
                            }
                        )
                        let headerCapsules = HStack(spacing: 6) {
                            repaymentCapsuleButton(holding: holding, cycle: holding.billingCycle, today: today)
                            annualFeeCapsuleButton(holding: holding, fee: fee, today: today)
                        }
                        .fixedSize()

                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 12) {
                                headerIdentity
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                headerCapsules
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                headerIdentity
                                DRFlowLayout(spacing: 6, lineSpacing: 6) {
                                    repaymentCapsuleButton(holding: holding, cycle: holding.billingCycle, today: today)
                                    annualFeeCapsuleButton(holding: holding, fee: fee, today: today)
                                }
                            }
                        }

                        // Imminent unpaid monthly repayment alert (within 5 days)
                        if let cycle = holding.billingCycle,
                           !cycle.isPaidForCurrentCycle(asOf: today),
                           let repayDue = cycle.currentDueDate(asOf: today) {
                            let repayDays = DRCalendar.dayDistance(from: today, to: repayDue)
                            if repayDays >= 0 && repayDays <= 5 {
                                imminentRepaymentBanner(holding: holding, cycle: cycle, due: repayDue, days: repayDays)
                            }
                        }

                        // Only surface an inline annual-fee alert when charged, unwaived, and due within 30 days.
                        if let fee, fee.policy == .charged,
                           !fee.isWaivedForCurrentCycle(asOf: today),
                           let due = fee.nextBillingDate(asOf: today) {
                            let days = DRCalendar.dayDistance(from: today, to: due)
                            if days >= 0 && days <= 30 {
                                imminentAnnualFeeBanner(holding: holding, fee: fee, due: due, days: days)
                            }
                        }

                        if !notices.isEmpty {
                            CardSpendNoticeView(sections: notices, onCopied: { message, url in
                                store.showToast(message, openURL: url)
                            })
                            .id(holding.id)
                        }

                        // 2A Dual-Track Monthly Todo Card (`① 本月可领` + `② 本月刷卡任务 → 下月解锁`)
                        if !todo.claimableRows.isEmpty || !todo.monthlyTasks.isEmpty {
                            monthlyTodoDualTrackCard(holding: holding, todo: todo)
                        }

                        // Future-period tracked plans (e.g. next-month subscribed/scheduled campaigns)
                        if !todo.upcomingTasks.isEmpty {
                            upcomingPlanCard(tasks: todo.upcomingTasks)
                        }

                        // Card Benefits & Allowance Pools
                        if !regularRows.isEmpty {
                            linkedEntitlementsCard(holding: holding, rows: regularRows, notices: notices, today: today)
                        } else if todo.claimableRows.isEmpty && todo.monthlyTasks.isEmpty && todo.upcomingTasks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("暂无绑定权益")
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                Text("可点击工具栏「+」为此卡片补充贵宾厅、接送机、返现或消费达标规则。")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .drElevatedCard(cornerRadius: 14)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 36)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drStableLegacyScrollbar()
                }
                .drStableDetailScroll(resetID: holdingId)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
                .background(DRColor.paper)
                .onChange(of: holdingId) { _, _ in
                    showAnnualFeePopover = false
                    showBillingPopover = false
                }
            } else {
                Text("未找到对应卡片")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DRColor.paper)
            }
        }
        .environment(\.isCompactDetail, compact)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 360 }) { next in
            if measuredCompact != next { measuredCompact = next }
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

    // MARK: - Monthly Statement & Repayment Capsule + Native Popover

    private func repaymentCapsuleButton(holding: HoldingRecord, cycle: CardBillingCycle?, today: CivilDate) -> some View {
        let due = cycle?.currentDueDate(asOf: today)
        let isPaid = cycle?.isPaidForCurrentCycle(asOf: today) ?? false
        let days = due.map { DRCalendar.dayDistance(from: today, to: $0) }
        let label: String = {
            if let due {
                return "还款 \(due.month)月\(due.day)日"
            }
            if let st = cycle?.statementDay {
                return "账单 \(st)日"
            }
            return "设还款日"
        }()
        let dotColor: Color? = {
            guard cycle != nil else { return nil }
            if isPaid { return DRColor.good }
            if let d = days, d >= 0 && d <= 5 { return DRColor.gold }
            return cycle?.autoRepayEnabled == true ? DRColor.good : DRColor.accent
        }()

        return Button {
            if cycle == nil {
                onEditHolding(holding)
            } else {
                showBillingPopover.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(verbatim: label)
                    .font(DRFont.footnoteStrong)
                    .monospacedDigit()
                if cycle != nil {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(DRColor.dim)
                }
            }
            .foregroundStyle(showBillingPopover ? DRColor.accent : DRColor.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                showBillingPopover ? DRColor.tint : DRColor.hover,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(showBillingPopover ? DRColor.accent.opacity(0.4) : DRColor.line, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.card.repaymentPopoverButton")
        .popover(isPresented: $showBillingPopover, arrowEdge: .bottom) {
            if let cycle {
                billingPopoverContent(holding: holding, cycle: cycle, today: today)
            }
        }
    }

    private func billingPopoverContent(holding: HoldingRecord, cycle: CardBillingCycle, today: CivilDate) -> some View {
        let due = cycle.currentDueDate(asOf: today)
        let nextSt = cycle.nextStatementDate(asOf: today)
        let isPaid = cycle.isPaidForCurrentCycle(asOf: today)
        let days = due.map { DRCalendar.dayDistance(from: today, to: $0) }
        let heroText: String = {
            guard let due else {
                return cycle.statementDay.map { "每月 \($0) 日出账" } ?? "已设置"
            }
            return "\(due.month)月\(due.day)日"
        }()
        let countdownText: String = {
            guard let d = days else { return "每月还款周期" }
            if isPaid { return "本期已还清" }
            return d == 0 ? "今天到期" : "距今还有 \(d) 天"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(due != nil && due == cycle.observedDueDate ? "本期还款日（银行短信）" : "下次账单还款日")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    Text(verbatim: heroText)
                        .font(.system(size: 26, weight: .bold))
                        .tracking(-0.6)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                }
                Spacer(minLength: 10)
                if isPaid {
                    SemanticTag("本期已还", tone: .positive)
                } else if let d = days, d <= 5 {
                    SemanticTag(d == 0 ? "今天到期" : "剩 \(d) 天", tone: .warning)
                } else if cycle.autoRepayEnabled {
                    SemanticTag("自动还款", tone: .positive)
                } else {
                    SemanticTag(countdownText, tone: .neutral)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text(cycle.dueRule == nil ? "账单信息" : "常规账单规则")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Spacer(minLength: 8)
                    Text(cycle.formattedRuleSummary)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .multilineTextAlignment(.trailing)
                }
                if let nextSt {
                    HStack(alignment: .top, spacing: 8) {
                        Text("下次出账日")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        Spacer(minLength: 8)
                        Text(verbatim: formatChineseBillingDate(nextSt))
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                    }
                }
                if let note = cycle.note, !note.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Text("备注")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        Spacer(minLength: 8)
                        Text(note)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(11)
            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(spacing: 0) {
                if due != nil {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("本期账单已还清")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("下个月自动复位为待还")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { isPaid },
                            set: { _ in
                                do {
                                    try store.toggleCardRepaymentPaid(holdingId: holding.id)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 6)
                    Rectangle().fill(DRColor.line).frame(height: 1)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("已开启自动还款")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                        Text("到期前提醒核对扣款余额")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { cycle.autoRepayEnabled },
                        set: { _ in
                            do {
                                try store.toggleCardAutoRepay(holdingId: holding.id)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.vertical, 6)

                if due != nil {
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("还款到期提醒")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("提前 3 天与 1 天发送通知")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { !cycle.reminderMuted },
                            set: { _ in
                                do {
                                    try store.toggleCardRepaymentReminderMute(holdingId: holding.id)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 6)
                }
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack {
                Text(cycle.dueRule == nil ? "未设置常规还款日" : "按常规日期顺延")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                Spacer()
                Button("编辑账单 / 还款日…") {
                    showBillingPopover = false
                    onEditHolding(holding)
                }
                .buttonStyle(.plain)
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.accent)
            }
        }
        .padding(16)
        .frame(width: 316)
    }

    private func imminentRepaymentBanner(holding: HoldingRecord, cycle: CardBillingCycle, due: CivilDate, days: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 14))
                .foregroundStyle(DRColor.gold)
            VStack(alignment: .leading, spacing: 1) {
                let dueStr = due.year == store.referenceDate.year
                    ? "\(due.month)月\(due.day)日"
                    : "\(due.year)年\(due.month)月\(due.day)日"
                Text(verbatim: "本期账单将于 \(dueStr) 到期还款（\(days == 0 ? "今天" : "还剩 \(days) 天")）")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.ink)
                let subtitle = cycle.observedDueDate == due ? "本期还款日来自银行短信" : cycle.formattedRuleSummary
                Text(cycle.autoRepayEnabled ? "已标记自动还款，请提前核对还款卡余额" : subtitle)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("标为已还") {
                do {
                    try store.toggleCardRepaymentPaid(holdingId: holding.id)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .buttonStyle(.drFlatChipCompact)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 3B-P1 Annual Fee Capsule & Native Popover

    private func annualFeeCapsuleButton(holding: HoldingRecord, fee: CardAnnualFee?, today: CivilDate) -> some View {
        let isWaived = fee?.isWaivedForCurrentCycle(asOf: today) ?? false
        let label: String = {
            guard let fee else { return "设置年费" }
            if fee.policy == .free { return "免年费" }
            return "年费 \(fee.formattedAmount)"
        }()
        let dotColor: Color? = {
            guard let fee else { return nil }
            if fee.policy == .free || isWaived { return DRColor.good }
            return DRColor.gold
        }()

        return Button {
            if fee == nil {
                onEditHolding(holding)
            } else {
                showAnnualFeePopover.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(verbatim: label)
                    .font(DRFont.footnoteStrong)
                    .monospacedDigit()
                if fee != nil {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(DRColor.dim)
                }
            }
            .foregroundStyle(showAnnualFeePopover ? DRColor.accent : DRColor.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                showAnnualFeePopover ? DRColor.tint : DRColor.hover,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(showAnnualFeePopover ? DRColor.accent.opacity(0.4) : DRColor.line, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.card.annualFeePopoverButton")
        .popover(isPresented: $showAnnualFeePopover, arrowEdge: .bottom) {
            if let fee {
                annualFeePopoverContent(holding: holding, fee: fee, today: today)
            }
        }
    }

    private func annualFeePopoverContent(holding: HoldingRecord, fee: CardAnnualFee, today: CivilDate) -> some View {
        let nextDue = fee.nextBillingDate(asOf: today)
        let isWaived = fee.isWaivedForCurrentCycle(asOf: today)
        let remaining = nextDue.flatMap { DRCalendar.dayDistance(from: today, to: $0) }
        let dueText: String = {
            guard let due = nextDue else { return fee.policy == .free ? "无需收取" : "未设置" }
            let base = formatChineseBillingDate(due)
            if fee.policy == .charged, let d = remaining, d >= 0 {
                return d == 0 ? "\(base)（今天）" : "\(base)（剩 \(d) 天）"
            }
            return base
        }()
        let cycleLabel = nextDue.map { "\($0.year) 年度轮次" } ?? "当前轮次"
        let waiverText = fee.policy == .free ? "终身 / 有效期内免年费" : (fee.formattedWaiverSummary ?? "未填写减免条件")

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "卡片年费 · \(cycleLabel)")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    Text(verbatim: fee.formattedAmount)
                        .font(.system(size: 26, weight: .bold))
                        .tracking(-0.6)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                }
                Spacer(minLength: 10)
                if fee.policy == .free {
                    SemanticTag("免年费", tone: .positive)
                } else {
                    SemanticTag(isWaived ? "本轮已免" : "本轮未免", tone: isWaived ? .positive : .warning)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text("下次收取日")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Spacer(minLength: 8)
                    Text(verbatim: dueText)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                }
                HStack(alignment: .top, spacing: 8) {
                    Text("减免条件")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Spacer(minLength: 8)
                    Text(waiverText)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if fee.policy == .charged {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("当前轮次已免年费")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("过收取日自动翻年并重置")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { isWaived },
                            set: { _ in
                                do {
                                    try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.drGreenSwitch)
                        .accessibilityLabel("当前轮次已免年费")
                    }
                    .padding(.vertical, 6)

                    if nextDue != nil {
                        Rectangle().fill(DRColor.line).frame(height: 1)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("年费提醒")
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.ink)
                                Text("收取日前 7 天、1 天提醒")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !fee.reminderMuted },
                                set: { _ in
                                    do {
                                        try store.toggleCardAnnualFeeReminderMute(holdingId: holding.id)
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.drGreenSwitch)
                            .accessibilityLabel("年费提醒")
                        }
                        .padding(.vertical, 6)
                    }
                }
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack {
                Text("每年仅需核对一次")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                Spacer()
                Button("编辑年费规则…") {
                    showAnnualFeePopover = false
                    onEditHolding(holding)
                }
                .buttonStyle(.plain)
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.accent)
            }
        }
        .padding(16)
        .frame(width: 316)
    }

    private func imminentAnnualFeeBanner(holding: HoldingRecord, fee: CardAnnualFee, due: CivilDate, days: Int) -> some View {
        let waiveButton = Button("标为已免") {
            do {
                try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .buttonStyle(.drFlatChipCompact)
        .fixedSize()

        return Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(DRColor.gold)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "年费 \(fee.formattedAmount) 将于 \(formatChineseBillingDate(due)) 收取（\(days == 0 ? "今天" : "还剩 \(days) 天")）")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            if let waiver = fee.formattedWaiverSummary {
                                Text(waiver)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        waiveButton
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(DRColor.gold)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: "年费 \(fee.formattedAmount) 将于 \(formatChineseBillingDate(due)) 收取（\(days == 0 ? "今天" : "还剩 \(days) 天")）")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                        if let waiver = fee.formattedWaiverSummary {
                            Text(waiver)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    waiveButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 2A Dual-Track Monthly Todo Card (`① 本月可领` + `② 本月刷卡 → 下月解锁`)

    private func monthlyTodoDualTrackCard(holding: HoldingRecord, todo: WalletCardTodoSummary) -> some View {
        let hasBoth = !todo.claimableRows.isEmpty && !todo.monthlyTasks.isEmpty
        return VStack(spacing: 0) {
            HStack {
                Text(hasBoth ? "本月待办 · 跨月刷领" : "本月待办")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Text(verbatim: hasBoth ? "先领上月，再刷下月" : "\(store.referenceDate.year)年\(store.referenceDate.month)月")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // Track ①: Claimable items this month (including previous-month earned rewards)
            ForEach(todo.claimableRows) { row in
                Rectangle().fill(DRColor.line).frame(height: 1)
                let isCrossMonthClaim = row.entitlement.title.contains("上月")
                    || row.displayValue.contains("次月")
                    || row.entitlement.title.contains("月月兑")
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(isCrossMonthClaim ? "① 本月可领 · 上月达标" : "① 本月可领")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.gold)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.sand, in: Capsule())
                            if let exp = row.expiryDisplay {
                                Text(verbatim: exp)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                            }
                        }
                        Text(row.entitlement.title)
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if !row.displayValue.isEmpty {
                            Text(row.displayValue)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelectEntitlement(holding.id, row.entitlement.id)
                    }

                    Button("我已领取") {
                        do {
                            try store.recordManualClaim(entitlementId: row.entitlement.id, expectedPayoutDeadline: nil)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.gold)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DRColor.sand, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(DRColor.sand.opacity(0.28))
            }

            // Track ②: Current-month spend tasks (unlocking current or next month rewards)
            ForEach(todo.monthlyTasks) { task in
                Rectangle().fill(DRColor.line).frame(height: 1)
                monthlySpendTaskRow(task: task, hasClaimTrack: !todo.claimableRows.isEmpty)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func monthlySpendTaskRow(task: TrackedCampaignRow, hasClaimTrack: Bool) -> some View {
        let tiers = (task.offer.planningRules?.tiers ?? []).sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        let highestTarget = tiers.last?.threshold
        let currentVal = task.headlineProgress?.value
        let isAchieved = store.isTaskSpendAchieved(task)
        let progressRatio: Double = {
            if isAchieved { return 1.0 }
            guard let target = highestTarget, target.minorUnits > 0,
                  let cur = currentVal, cur.unit == target.unit else { return 0 }
            return min(1.0, max(0.0, Double(cur.minorUnits) / Double(target.minorUnits)))
        }()
        let remainingMinor: Int64? = {
            guard let target = highestTarget, target.minorUnits > 0 else { return nil }
            if isAchieved { return 0 }
            let cur = (currentVal?.unit == target.unit ? currentVal?.minorUnits : 0) ?? 0
            return max(0, target.minorUnits - cur)
        }()
        let isCrossMonthUnlock = task.offer.title.contains("月月兑")
            || task.offer.title.contains("36+1")
            || (task.offer.userNotes?.contains("次月") == true)
            || task.offer.benefit.contains("次月")
        let hasAutoRollingPool = store.hasLinkedRollingPool(forOfferId: task.id)
        let needsEnrollment = store.taskNeedsEnrollment(task)
        let hasSpendTarget = highestTarget.map { $0.minorUnits > 0 } ?? false
        let nextTier = task.offer.planningRules?.nextUnachievedTier(for: currentVal)
        let currentMinorForUnit: Int64 = {
            guard let target = highestTarget, let cur = currentVal, cur.unit == target.unit else { return 0 }
            return cur.minorUnits
        }()
        let isMonthlyCycle = task.offer.planningRules?.usesMonthlySpendLabels ?? true
        let taskKindLabel: String = {
            if !hasSpendTarget && needsEnrollment {
                return hasClaimTrack ? "② 活动报名" : "活动报名"
            }
            if !isMonthlyCycle {
                return hasClaimTrack ? "② 刷卡任务" : "刷卡任务"
            }
            return hasClaimTrack ? "② 本月刷卡任务" : "本月刷卡任务"
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(taskKindLabel)
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DRColor.tint, in: Capsule())
                        if needsEnrollment {
                            Text("待报名")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.gold)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.sand, in: Capsule())
                        }
                        if isCrossMonthUnlock {
                            Text("次月解锁")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.hover, in: Capsule())
                        }
                        if hasAutoRollingPool {
                            Text("达标自动记点")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.good)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.mint, in: Capsule())
                        }
                        if task.includesAutoSpendEstimate {
                            Text("按推送预估")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.hover, in: Capsule())
                        }
                    }

                    Text(task.offer.title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(task.offer.benefit)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenTrackedOffer?(task.id)
                }

                HStack(spacing: 6) {
                    if needsEnrollment {
                        Button("我已报名") {
                            do {
                                try store.confirmTaskEnrollment(for: task)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.gold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DRColor.sand, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    if let onOpenProgress, hasSpendTarget || !needsEnrollment {
                        Button("记进度") {
                            onOpenProgress(task.id)
                        }
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DRColor.tint, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize()
            }

            if let target = highestTarget, target.minorUnits > 0 {
                let curDisplay = currentVal.map(formatScaledQuantity)
                    ?? formatScaledQuantity(ScaledQuantity(minorUnits: 0, unit: target.unit))
                let targetDisplay = formatScaledQuantity(target)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: "\(isMonthlyCycle ? "本月已刷" : "当期已刷") \(curDisplay) / \(targetDisplay)")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                        Spacer()
                        if isAchieved || remainingMinor == 0 {
                            Text("已达标 ✓")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.good)
                        } else if let nextTier, nextTier.threshold.minorUnits < target.minorUnits,
                                  nextTier.threshold.unit == target.unit {
                            let gap = max(0, nextTier.threshold.minorUnits - currentMinorForUnit)
                            let gapQty = ScaledQuantity(minorUnits: gap, unit: target.unit)
                            let rewardHint = nextTier.rewardQuantity.map { "→ \($0.formattedString)" } ?? ""
                            Text(verbatim: "下一档差 \(formatScaledQuantity(gapQty)) \(rewardHint)")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.accent)
                                .monospacedDigit()
                        } else if let rem = remainingMinor {
                            let remQty = ScaledQuantity(minorUnits: rem, unit: target.unit)
                            Text(verbatim: "还差 \(formatScaledQuantity(remQty))")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.accent)
                                .monospacedDigit()
                        }
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DRColor.hover)
                            Capsule()
                                .fill(progressRatio >= 1.0 ? DRColor.good : DRColor.accent)
                                .frame(width: max(progressRatio > 0 ? 6 : 0, geo.size.width * progressRatio))
                        }
                    }
                    .frame(height: 6)

                    if tiers.count > 1 {
                        HStack(spacing: 6) {
                            ForEach(Array(tiers.enumerated()), id: \.offset) { _, tier in
                                let reached = isAchieved || (tier.threshold.unit == target.unit && currentMinorForUnit >= tier.threshold.minorUnits)
                                let isNext = !reached && nextTier?.threshold == tier.threshold
                                let rewardText = tier.rewardQuantity?.formattedString ?? shortTierRewardLabel(tier.reward)
                                HStack(spacing: 3) {
                                    if reached {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                    }
                                    Text(verbatim: "\(compactTierThreshold(tier.threshold)) · \(rewardText)")
                                        .font(DRFont.caption)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                                .foregroundStyle(reached ? DRColor.good : (isNext ? DRColor.accent : DRColor.dim))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    reached ? DRColor.mint : (isNext ? DRColor.tint : DRColor.hover),
                                    in: Capsule()
                                )
                            }
                        }
                    }
                }
            } else if task.headlineProgress != nil || isAchieved
                        || (!needsEnrollment && task.offer.planningRules?.enrollmentMode != .manual) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let cur = currentVal {
                        let cutoffSuffix = task.headlineProgress?.cutoffDate.map { " · 截至 \($0.month)月\($0.day)日" } ?? ""
                        Text(verbatim: "\(isMonthlyCycle ? "本月已刷" : "当期已刷") \(formatScaledQuantity(cur))\(cutoffSuffix)")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                    } else if let progress = task.headlineProgress {
                        let cleaned = progress.label
                            .replacingOccurrences(of: "手动记录 · ", with: "")
                            .replacingOccurrences(of: "官方进度 · ", with: "")
                        let cutoffSuffix = progress.cutoffDate.map { " · 截至 \($0.month)月\($0.day)日" } ?? ""
                        Text(verbatim: "\(cleaned)\(cutoffSuffix)")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                    } else {
                        Text(verbatim: isMonthlyCycle ? "本月暂未记进度" : "当期暂未记进度")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer(minLength: 8)
                    if isAchieved {
                        Text("已达标 ✓")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.good)
                    } else {
                        Text("未设达标门槛")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.gold)
                    }
                }
            }

            if isCrossMonthUnlock || hasAutoRollingPool {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text(hasAutoRollingPool ? "记进度达标后自动关联次月点数并计算滚动过期日" : "本月消费达标后于次月解锁领取 / 到账")
                        .font(DRFont.caption)
                }
                .foregroundStyle(DRColor.dim)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Upcoming Period Plan Card (`下期计划`)

    private func upcomingPlanCard(tasks: [TrackedCampaignRow]) -> some View {
        let distinctPeriods = Set(tasks.map(\.currentParticipation.periodKey))
        let headerPeriodText: String = {
            if distinctPeriods.count == 1, let key = distinctPeriods.first {
                return upcomingPeriodLabel(key)
            }
            return "\(tasks.count) 项待生效"
        }()

        return VStack(spacing: 0) {
            HStack {
                Text("下期计划")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Text(verbatim: headerPeriodText)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ForEach(tasks) { task in
                Rectangle().fill(DRColor.line).frame(height: 1)
                upcomingPlanTaskRow(task: task)
            }
        }
        .drElevatedCard(cornerRadius: 14)
        .accessibilityIdentifier("wallet.card.upcomingPlanCard")
    }

    private func upcomingPlanTaskRow(task: TrackedCampaignRow) -> some View {
        let tiers = (task.offer.planningRules?.tiers ?? []).sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
        let needsEnrollment = store.taskNeedsEnrollment(task)
        let isEnrolled = task.currentParticipation.enrollmentState == .enrolled
        let periodText = upcomingPeriodLabel(task.currentParticipation.periodKey)
        let reminderText = upcomingReminderLabel(for: task)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    DRFlowLayout(spacing: 6, lineSpacing: 5) {
                        Text(verbatim: "\(periodText)生效")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DRColor.hover, in: Capsule())
                        if isEnrolled {
                            Text("已报名")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.good)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.mint, in: Capsule())
                        } else if needsEnrollment {
                            Text("待报名")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.gold)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DRColor.sand, in: Capsule())
                        }
                        if let reminderText {
                            HStack(spacing: 3) {
                                Image(systemName: "bell.fill")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text(verbatim: reminderText)
                            }
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DRColor.tint, in: Capsule())
                            .monospacedDigit()
                        }
                    }

                    Text(task.offer.title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(task.offer.benefit)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenTrackedOffer?(task.id)
                }

                if needsEnrollment {
                    Button("我已报名") {
                        do {
                            try store.confirmTaskEnrollment(for: task)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.gold)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DRColor.sand, in: Capsule())
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }

            if tiers.count == 1, let only = tiers.first, only.threshold.minorUnits > 0 {
                Text(verbatim: "计划目标 \(formatScaledQuantity(only.threshold))")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            } else if tiers.count > 1 {
                DRFlowLayout(spacing: 6, lineSpacing: 5) {
                    ForEach(Array(tiers.enumerated()), id: \.offset) { _, tier in
                        let rewardText = tier.rewardQuantity?.formattedString ?? shortTierRewardLabel(tier.reward)
                        Text(verbatim: "\(compactTierThreshold(tier.threshold)) · \(rewardText)")
                            .font(DRFont.caption)
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(DRColor.dim)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(DRColor.hover, in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func upcomingPeriodLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        if parts.count == 2, parts[0].count == 4, parts[0].allSatisfy(\.isNumber) {
            let second = String(parts[1])
            if let month = Int(second), (1...12).contains(month) {
                return "\(parts[0])年\(month)月"
            }
            if second.uppercased().hasPrefix("Q"), let q = Int(second.dropFirst()), (1...4).contains(q) {
                return "\(parts[0])年 Q\(q)"
            }
        }
        if trimmed.count == 4, trimmed.allSatisfy(\.isNumber) {
            return "\(trimmed)年"
        }
        return trimmed.isEmpty ? "下期" : trimmed
    }

    private func upcomingReminderLabel(for task: TrackedCampaignRow) -> String? {
        let active = task.currentParticipation.personalReminders.compactMap { rem -> (Date, String)? in
            guard rem.enabled, rem.deletedAt == nil,
                  let date = ISO8601Timestamp.date(from: rem.fireAt) else {
                return nil
            }
            return (date, rem.timeZone)
        }
        guard let earliest = active.min(by: { $0.0 < $1.0 }) else { return nil }
        let tz = TimeZone(identifier: earliest.1) ?? TimeZone(identifier: "Asia/Shanghai") ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let comps = cal.dateComponents([.month, .day, .hour, .minute], from: earliest.0)
        guard let month = comps.month, let day = comps.day else { return nil }
        let hhmm = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
        return "提醒 \(month)月\(day)日 \(hhmm)"
    }

    // MARK: - Rich Linked Benefits List

    private func linkedEntitlementsCard(
        holding: HoldingRecord, rows: [WalletEntitlementRow], notices: [CardSpendNoticeSection], today: CivilDate
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("卡面权益 · \(rows.count)")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Text("点击查看台账")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ForEach(rows) { row in
                Rectangle().fill(DRColor.line).frame(height: 1)
                let ent = row.entitlement
                let canQuickDeduct = ent.family == .allowancePool
                    && (row.balance?.minorUnits ?? 0) >= ScaledQuantity.scaleFactor
                let rollingEarliest = ent.earliestRollingExpiryBatch(asOf: today)
                let rollingPending = ent.usesRollingBatches ? ent.resolvedRollingBatches(asOf: today).pending : []
                let isDepleted = ent.state == .used
                    || (ent.family == .allowancePool
                        && (row.balance.map { $0.minorUnits <= 0 } ?? false)
                        && !(ent.usesRollingBatches && !rollingPending.isEmpty))
                let isSoon: Bool = {
                    if isDepleted { return false }
                    if ent.usesRollingBatches {
                        return (rollingEarliest?.daysRemaining ?? Int.max) <= 14
                    }
                    return isExpiringSoon(ent.expiresAt, today: today)
                }()

                // Keep the original rule one click away without repeating its calculation below the notice.
                let trimmedValue = notices.contains { $0.id == row.id }
                    ? "" : row.displayValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let showValueInline = !trimmedValue.isEmpty
                    && trimmedValue.count <= 12
                    && !trimmedValue.contains("·")
                    && !trimmedValue.contains("，")
                    && !trimmedValue.contains("。")

                let trailingControls = HStack(spacing: 8) {
                    if showValueInline {
                        Text(verbatim: trimmedValue)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(isDepleted ? DRColor.dim : DRColor.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if canQuickDeduct {
                        Button("-1") {
                            do {
                                _ = try store.deductSharedPool(
                                    entitlementId: ent.id,
                                    minorUnits: ScaledQuantity.scaleFactor
                                )
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(DRColor.tint, in: Capsule())
                        .buttonStyle(.plain)
                        .help("记录使用 1 次 / 1 点")
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DRColor.dim)
                }
                .fixedSize(horizontal: true, vertical: false)

                let rowLeadingInfo = VStack(alignment: .leading, spacing: 3) {
                    Text(ent.title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if !trimmedValue.isEmpty && !showValueInline {
                        Text(verbatim: trimmedValue)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 6) {
                        if isDepleted {
                            Text("已用完")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DRColor.hover, in: Capsule())
                        } else if let exp = row.expiryDisplay {
                            Text(verbatim: exp)
                                .font(DRFont.captionStrong)
                                .foregroundStyle(isSoon ? DRColor.gold : DRColor.dim)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(isSoon ? DRColor.sand : DRColor.hover, in: Capsule())
                        } else {
                            Text("常驻权益")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if rollingEarliest != nil, let firstPending = rollingPending.first {
                            let totalPending = rollingPending.reduce(Int64(0)) { $0 + $1.quantity.minorUnits }
                            let pQty = ScaledQuantity(minorUnits: totalPending, unit: firstPending.quantity.unit)
                            Text(verbatim: "待到账 \(pQty.formattedString)")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DRColor.tint, in: Capsule())
                        } else if let change = row.latestChangeText {
                            Text(change)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onSelectEntitlement(holding.id, ent.id)
                }

                Group {
                    if isCompact {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: benefitSymbol(for: ent.family))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(DRColor.accent)
                                    .frame(width: 28, height: 28)
                                    .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                rowLeadingInfo
                            }
                            HStack {
                                Spacer()
                                trailingControls
                            }
                        }
                    } else {
                        HStack(alignment: .center, spacing: 11) {
                            Image(systemName: benefitSymbol(for: ent.family))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(DRColor.accent)
                                .frame(width: 28, height: 28)
                                .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            rowLeadingInfo
                            trailingControls
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func benefitSymbol(for family: WalletFamily) -> String {
        switch family {
        case .allowancePool: return "square.stack.3d.up"
        case .voucherInstance: return "ticket"
        case .pointsMilesAccount: return "airplane"
        case .membershipStatus: return "crown"
        case .standingPrivilege: return "sparkles"
        case .recurringClaimRight: return "gift"
        }
    }

    private func isExpiringSoon(_ rawExpiry: String?, today: CivilDate) -> Bool {
        guard let rawExpiry, let parsed = CalendarPlanner.parseDeadline(rawExpiry) else { return false }
        let day: CivilDate = switch parsed {
        case .dateOnly(let d): d
        case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
        }
        let dist = DRCalendar.dayDistance(from: today, to: day)
        return dist >= 0 && dist <= 14
    }

    private func formatScaledQuantity(_ qty: ScaledQuantity) -> String {
        let num = qty.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
        switch qty.unit {
        case .cny: return "¥\(num)"
        case .usd: return "$\(num)"
        case .hkd: return "HK$\(num)"
        case .count: return "\(num) 笔"
        case .points: return "\(num) 点"
        case .miles: return "\(num) 里程"
        case .percent: return "\(num)%"
        }
    }

    private func compactTierThreshold(_ qty: ScaledQuantity) -> String {
        let val = Double(qty.minorUnits) / Double(ScaledQuantity.scaleFactor)
        switch qty.unit {
        case .cny:
            if val >= 10_000, val.truncatingRemainder(dividingBy: 10_000) == 0 {
                return "¥\(Int(val / 10_000))万"
            }
            if val >= 1_000, val.truncatingRemainder(dividingBy: 1_000) == 0 {
                return "¥\(Int(val / 1_000))k"
            }
            return "¥\(Int(val.rounded()).formatted(.number.grouping(.automatic)))"
        case .count:
            return "\(Int(val.rounded()))笔"
        default:
            return formatScaledQuantity(qty)
        }
    }

    private func shortTierRewardLabel(_ reward: String) -> String {
        let trimmed = reward.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("年费") { return "免年费" }
        if trimmed.count <= 8 { return trimmed }
        return String(trimmed.prefix(8))
    }

    private func cardSpecsSubtitle(_ holding: HoldingRecord) -> String {
        let issuer = IssuerRegistry.canonicalName(for: holding.institution)
        return ([issuer] + cardSpecTokens(holding)).joined(separator: " · ")
    }

    private func cardSpecTokens(_ holding: HoldingRecord) -> [String] {
        var parts: [String] = []
        if let cardType = holding.cardType {
            parts.append(cardType == .credit ? "信用卡" : "借记卡")
        }
        if let network = holding.network {
            let label: String = switch network {
            case .unionpay: "银联"
            case .visa: "Visa"
            case .mastercard: "Mastercard"
            case .amex: "Amex"
            case .jcb: "JCB"
            }
            parts.append(label)
        }
        if let tier = holding.tier {
            let label: String = switch tier {
            case .classic: "普卡"
            case .gold: "金卡"
            case .platinum: "白金卡"
            case .infinite: "无限 / 钻石"
            }
            parts.append(label)
        }
        if let region = holding.region?.trimmingCharacters(in: .whitespacesAndNewlines),
           !region.isEmpty,
           region.lowercased() != "cn" {
            parts.append(region)
        }
        return parts
    }
}

private func formatChineseBillingDate(_ date: CivilDate) -> String {
    "\(date.year)年\(date.month)月\(date.day)日"
}

// MARK: - Monthly Statement & Repayment Editor Form State

public struct CardBillingCycleFormState: Equatable {
    public enum DueMode: String, CaseIterable, Identifiable {
        case unset
        case fixedDay
        case daysAfterStatement

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .unset: return "未设置"
            case .fixedDay: return "每月固定日"
            case .daysAfterStatement: return "账单日后 N 天"
            }
        }
    }

    public var statementDayText: String = ""
    public var dueMode: DueMode = .unset
    public var dueValueText: String = ""
    public var autoRepayEnabled: Bool = false
    public var reminderMuted: Bool = false
    public var note: String = ""
    public var preservedPaidForDueDate: CivilDate?
    public var preservedLastSyncedSourceAt: String?
    private var observedDueDate: CivilDate?
    private var originalDueRule: RepaymentDueRule?

    public init(from cycle: CardBillingCycle? = nil) {
        guard let cycle else { return }
        if let st = cycle.statementDay {
            self.statementDayText = "\(st)"
        }
        switch cycle.dueRule {
        case .fixedDay(let d):
            self.dueMode = .fixedDay
            self.dueValueText = "\(d)"
        case .daysAfterStatement(let offset):
            self.dueMode = .daysAfterStatement
            self.dueValueText = "\(offset)"
        case nil:
            self.dueMode = .unset
            self.dueValueText = ""
        }
        self.autoRepayEnabled = cycle.autoRepayEnabled
        self.reminderMuted = cycle.reminderMuted
        self.note = cycle.note ?? ""
        self.preservedPaidForDueDate = cycle.paidForDueDate
        self.preservedLastSyncedSourceAt = cycle.lastSyncedSourceAt
        self.observedDueDate = cycle.observedDueDate
        self.originalDueRule = cycle.dueRule
    }

    public struct ValidationError: Error, LocalizedError, Equatable, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public func build() -> Result<CardBillingCycle?, ValidationError> {
        let trimmedSt = statementDayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let stDay: Int?
        if trimmedSt.isEmpty {
            stDay = nil
        } else if let n = Int(trimmedSt), (1...31).contains(n) {
            stDay = n
        } else {
            return .failure(ValidationError(message: "每月账单日须为 1–31 之间的整数。"))
        }

        let rule: RepaymentDueRule?
        let trimmedVal = dueValueText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch dueMode {
        case .unset:
            rule = nil
        case .fixedDay:
            guard let n = Int(trimmedVal), (1...31).contains(n) else {
                return .failure(ValidationError(message: "每月固定还款日须为 1–31 之间的整数。"))
            }
            rule = .fixedDay(n)
        case .daysAfterStatement:
            guard stDay != nil else {
                return .failure(ValidationError(message: "选择「账单日后 N 天」时请先填写每月账单日。"))
            }
            guard let n = Int(trimmedVal), (1...60).contains(n) else {
                return .failure(ValidationError(message: "免息间隔天数须为 1–60 之间的整数。"))
            }
            rule = .daysAfterStatement(n)
        }

        let cycle = CardBillingCycle(
            statementDay: stDay,
            dueRule: rule,
            autoRepayEnabled: autoRepayEnabled,
            note: note,
            reminderMuted: reminderMuted,
            paidForDueDate: preservedPaidForDueDate,
            observedDueDate: rule == originalDueRule ? observedDueDate : nil,
            lastSyncedSourceAt: preservedLastSyncedSourceAt
        )
        return .success(cycle.isEmpty ? nil : cycle)
    }
}

struct CardBillingCycleFormSection: View {
    @Binding var state: CardBillingCycleFormState
    var labelWidth: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("账单与还款日")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Text("每月自动顺延")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }

            row("每月账单日") {
                HStack(spacing: 6) {
                    TextField("账单日", text: $state.statementDayText, prompt: Text("选填，1–31"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                    Text("日")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            }

            row("还款日规则") {
                Picker("还款日规则", selection: $state.dueMode) {
                    ForEach(CardBillingCycleFormState.DueMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if state.dueMode != .unset {
                row(state.dueMode == .fixedDay ? "每月还款日" : "账单日后") {
                    HStack(spacing: 6) {
                        TextField(
                            state.dueMode == .fixedDay ? "还款日" : "天数",
                            text: $state.dueValueText,
                            prompt: Text(state.dueMode == .fixedDay ? "1–31" : "如 19 或 20")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                        Text(state.dueMode == .fixedDay ? "日" : "天还款")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                    }
                }
            }

            row("自动还款") {
                Toggle("已开通银行自动扣款还款", isOn: $state.autoRepayEnabled)
                    .font(DRFont.footnote)
            }

            if state.dueMode != .unset {
                row("到期通知") {
                    Toggle("还款日前 3 天与 1 天发送提醒", isOn: Binding(
                        get: { !state.reminderMuted },
                        set: { state.reminderMuted = !$0 }
                    ))
                    .font(DRFont.footnote)
                }
            }

            row("还款备注") {
                TextField("还款备注", text: $state.note, prompt: Text("选填，如绑定招行储蓄卡自动扣款"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: labelWidth, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

