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

// MARK: - Wallet Card Annual Fee Detail View (Right Editorial Pane)

/// Editorial Card Detail surface showing structured annual fee, next auto-rolled billing date,
/// waiver rule, current-cycle toggle, reminder switch, and linked entitlements.
public struct WalletCardDetailView: View {
    let store: WorkspaceStore
    let holdingId: String
    let onEditHolding: (HoldingRecord) -> Void
    let onSelectEntitlement: (String, String) -> Void

    @Environment(\.isCompactDetail) private var envIsCompact
    @State private var measuredCompact = false
    @State private var errorMessage: String?

    private var isCompact: Bool { envIsCompact || measuredCompact }

    public init(
        store: WorkspaceStore,
        holdingId: String,
        onEditHolding: @escaping (HoldingRecord) -> Void,
        onSelectEntitlement: @escaping (String, String) -> Void
    ) {
        self.store = store
        self.holdingId = holdingId
        self.onEditHolding = onEditHolding
        self.onSelectEntitlement = onSelectEntitlement
    }

    public var body: some View {
        let compact = envIsCompact || measuredCompact
        Group {
            if let holding = store.holdings.first(where: { $0.id == holdingId && $0.active }) {
                let today = store.referenceDate
                let fee = holding.annualFee
                let linkedGroup = store.walletCardGroups(statusFilter: .current, institutionKey: nil)
                    .first(where: { $0.holding?.id == holding.id })

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        RecordIdentityHeaderView(
                            issuer: "\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")",
                            subtitle: cardSpecsSubtitle(holding),
                            onTapIssuer: {
                                store.openInstitution(IssuerRegistry.canonicalKey(for: holding.institution))
                            },
                            leading: {
                                IssuerMarkView(issuer: holding.institution, size: 40, cornerRadius: 10)
                            }
                        )

                        heroBlock(holding: holding, fee: fee, today: today)

                        if let fee {
                            annualFeeMetadataGrid(holding: holding, fee: fee, today: today)

                            if fee.policy == .charged {
                                annualFeeControlCard(holding: holding, fee: fee, today: today)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("尚未设置年费信息")
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                Text("记录年费金额、减免条件与下次收取日后，系统会自动按年翻篇并重置本轮免年费状态。")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                Button("设置年费信息") {
                                    onEditHolding(holding)
                                }
                                .buttonStyle(.drCompactNeutral)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .drElevatedCard(cornerRadius: 14)
                        }

                        if let rows = linkedGroup?.rows, !rows.isEmpty {
                            linkedEntitlementsCard(holding: holding, rows: rows)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 36)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
                .background(DRColor.paper)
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

    private func heroBlock(holding: HoldingRecord, fee: CardAnnualFee?, today: CivilDate) -> some View {
        let isWaived = fee?.isWaivedForCurrentCycle(asOf: today) ?? false
        return VStack(alignment: .leading, spacing: 4) {
            Text("卡片年费")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DRColor.ink)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(fee?.formattedAmount ?? "未设置")
                    .font(DRFont.heroMetric)
                    .tracking(-1)
                    .foregroundStyle(fee == nil ? DRColor.dim : DRColor.ink)
                    .monospacedDigit()

                if let fee {
                    switch fee.policy {
                    case .free:
                        SemanticTag("免年费", tone: .positive)
                    case .charged:
                        SemanticTag(isWaived ? "本轮已免" : "本轮未免", tone: isWaived ? .positive : .warning)
                    }
                }
            }
        }
    }

    private func annualFeeMetadataGrid(holding: HoldingRecord, fee: CardAnnualFee, today: CivilDate) -> some View {
        let nextDue = fee.nextBillingDate(asOf: today)
        let isWaived = fee.isWaivedForCurrentCycle(asOf: today)
        let remaining = nextDue.flatMap { DRCalendar.dayDistance(from: today, to: $0) }
        let dueDisplay = nextDue.map(formatChineseBillingDate) ?? (fee.policy == .free ? "无需收取" : "未设置")
        let remainingDisplay: (text: String, urgent: Bool)? = {
            guard fee.policy == .charged, let days = remaining, days >= 0 else { return nil }
            let text = days == 0 ? "今天收取" : "还剩 \(days) 天"
            return (text, !isWaived && days <= 30)
        }()

        let cycleDisplay: String = {
            if fee.policy == .free { return "免年费" }
            let prefix = nextDue.map { "\($0.year) 年度轮次" } ?? "当前轮次"
            return "\(prefix) · \(isWaived ? "已免年费" : "未免年费")"
        }()

        let waiverDisplay: String = {
            if fee.policy == .free { return "终身 / 有效期内免年费" }
            return fee.formattedWaiverSummary ?? "未填写减免条件"
        }()

        return VStack(spacing: 0) {
            let row1 = isCompact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row1 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("下次收取日")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    HStack(spacing: 4) {
                        Text(verbatim: dueDisplay)
                            .foregroundStyle(DRColor.ink)
                        if let rem = remainingDisplay {
                            Text("·")
                                .foregroundStyle(DRColor.dim)
                            Text(verbatim: rem.text)
                                .foregroundStyle(rem.urgent ? DRColor.gold : DRColor.dim)
                        }
                    }
                    .font(DRFont.subheadlineStrong)
                    .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !isCompact { Rectangle().fill(DRColor.line).frame(width: 1) }
                else { Rectangle().fill(DRColor.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 4) {
                    Text("当前轮次状态")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(verbatim: cycleDisplay)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(isWaived ? DRColor.good : DRColor.ink)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            let row2 = isCompact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row2 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("年费减免条件")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(waiverDisplay)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !isCompact { Rectangle().fill(DRColor.line).frame(width: 1) }
                else { Rectangle().fill(DRColor.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 4) {
                    Text("卡片规格")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(cardSpecsBody(holding))
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func annualFeeControlCard(holding: HoldingRecord, fee: CardAnnualFee, today: CivilDate) -> some View {
        let isWaived = fee.isWaivedForCurrentCycle(asOf: today)
        let nextDue = fee.nextBillingDate(asOf: today)

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                let cycleSubtext: String = nextDue.map {
                    "\(formatChineseBillingDate($0))轮次 · 过收取日自动翻年并重置"
                } ?? "已手动标记当前轮次免年费状态"
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前轮次已免年费")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                    Text(verbatim: cycleSubtext)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            if nextDue != nil {
                Rectangle().fill(DRColor.line).frame(height: 1)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("年费提醒 · 提前 7 天、1 天")
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.ink)
                        Text(isWaived ? "本轮已免年费，下个轮次将自动恢复提醒" : "本轮未免时将在收取日前发送提醒")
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
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func linkedEntitlementsCard(holding: HoldingRecord, rows: [WalletEntitlementRow]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("绑定权益 · \(rows.count)")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ForEach(rows) { row in
                Rectangle().fill(DRColor.line).frame(height: 1)
                Button {
                    onSelectEntitlement(holding.id, row.entitlement.id)
                } label: {
                    HStack(spacing: 10) {
                        Text(row.entitlement.title)
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if !row.displayValue.isEmpty {
                            Text(row.displayValue)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DRColor.dim)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func cardSpecsSubtitle(_ holding: HoldingRecord) -> String {
        let issuer = IssuerRegistry.canonicalName(for: holding.institution)
        return ([issuer] + cardSpecTokens(holding)).joined(separator: " · ")
    }

    private func cardSpecsBody(_ holding: HoldingRecord) -> String {
        let tokens = cardSpecTokens(holding)
        return tokens.isEmpty ? "银行卡" : tokens.joined(separator: " · ")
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
        if let region = holding.region, !region.isEmpty {
            parts.append(region)
        }
        return parts
    }
}

private func formatChineseBillingDate(_ date: CivilDate) -> String {
    "\(date.year)年\(date.month)月\(date.day)日"
}
