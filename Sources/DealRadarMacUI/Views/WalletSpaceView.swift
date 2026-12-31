import DealRadarCore
import DealRadarMacEngine
import SwiftUI

/// Card-focused filter bar for `卡包 → 我的卡片` (`全部` / `本月待办 N` / `待完成 N` / `查还款 N` / `查年费 N`).
public struct WalletHeaderControlsView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        if store.walletDisplayMode == .byCard && !store.holdings.filter({ $0.active }).isEmpty {
            let todoCount = store.walletTodoCardCount()
            let incompleteCount = store.walletIncompleteTaskCardCount()
            let repayCount = store.configuredRepaymentCardCount()
            let unwaivedCount = store.unwaivedAnnualFeeCardCount()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    allCardsPill(
                        isSelected: !store.walletTodoOnly
                            && !store.walletIncompleteTasksOnly
                            && !store.walletRepaymentMode
                            && !store.walletUnwaivedAnnualFeeOnly
                    )
                    monthlyTodoPill(
                        count: todoCount,
                        isSelected: store.walletTodoOnly
                            && !store.walletIncompleteTasksOnly
                            && !store.walletRepaymentMode
                            && !store.walletUnwaivedAnnualFeeOnly
                    )
                    incompleteTasksPill(
                        count: incompleteCount,
                        isSelected: store.walletIncompleteTasksOnly
                            && !store.walletRepaymentMode
                            && !store.walletUnwaivedAnnualFeeOnly
                    )
                    repaymentPill(
                        count: repayCount,
                        isSelected: store.walletRepaymentMode && !store.walletUnwaivedAnnualFeeOnly
                    )
                    unwaivedAnnualFeePill(
                        count: unwaivedCount,
                        isSelected: store.walletUnwaivedAnnualFeeOnly
                    )
                }
                .padding(.horizontal, 14)
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
        }
    }

    private func allCardsPill(isSelected: Bool) -> some View {
        Button {
            store.walletTodoOnly = false
            store.walletIncompleteTasksOnly = false
            store.walletRepaymentMode = false
            store.walletUnwaivedAnnualFeeOnly = false
        } label: {
            Text("全部")
                .font(DRFont.footnoteStrong)
                .foregroundStyle(isSelected ? Color.white : DRColor.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.filter.allCards")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func monthlyTodoPill(count: Int, isSelected: Bool) -> some View {
        Button {
            if isSelected {
                store.walletTodoOnly = false
            } else {
                store.walletTodoOnly = true
                store.walletIncompleteTasksOnly = false
                store.walletRepaymentMode = false
                store.walletUnwaivedAnnualFeeOnly = false
            }
        } label: {
            HStack(spacing: 3) {
                Text("本月待办")
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.9 : 0.78)
                }
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(isSelected ? Color.white : (count > 0 ? DRColor.accent : DRColor.ink))
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(isSelected ? DRColor.solid : (count > 0 ? DRColor.tint : DRColor.hover), in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.filter.monthlyTodo")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func incompleteTasksPill(count: Int, isSelected: Bool) -> some View {
        Button {
            if isSelected {
                store.walletIncompleteTasksOnly = false
            } else {
                store.walletIncompleteTasksOnly = true
                store.walletTodoOnly = false
                store.walletRepaymentMode = false
                store.walletUnwaivedAnnualFeeOnly = false
            }
        } label: {
            HStack(spacing: 3) {
                Text("待完成")
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.9 : 0.78)
                }
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(isSelected ? Color.white : (count > 0 ? DRColor.accent : DRColor.ink))
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(isSelected ? DRColor.solid : (count > 0 ? DRColor.tint : DRColor.hover), in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.filter.incompleteTasks")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func repaymentPill(count: Int, isSelected: Bool) -> some View {
        Button {
            if isSelected {
                store.walletRepaymentMode = false
            } else {
                store.walletRepaymentMode = true
                store.walletTodoOnly = false
                store.walletIncompleteTasksOnly = false
                store.walletUnwaivedAnnualFeeOnly = false
            }
        } label: {
            HStack(spacing: 3) {
                Text("查还款")
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.9 : 0.65)
                }
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(isSelected ? Color.white : DRColor.dim)
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.filter.repayment")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func unwaivedAnnualFeePill(count: Int, isSelected: Bool) -> some View {
        Button {
            if isSelected {
                store.walletUnwaivedAnnualFeeOnly = false
            } else {
                store.walletUnwaivedAnnualFeeOnly = true
                store.walletTodoOnly = false
                store.walletIncompleteTasksOnly = false
                store.walletRepaymentMode = false
            }
        } label: {
            HStack(spacing: 3) {
                Text("查年费")
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.9 : 0.65)
                }
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(isSelected ? Color.white : DRColor.dim)
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallet.filter.unwaivedAnnualFee")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Status filter bar for `权益券 → 按状态` (`当前 / 待领取 / 可用 / 待发放 / 已使用 / 已过期`).
public struct BenefitsHeaderControlsView: View {
    @Bindable var store: WorkspaceStore

    private static let primaryFilters: [WalletStatusFilter] = [
        .current, .claimable, .available, .promised, .used, .expired
    ]

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let filters: [WalletStatusFilter] = Self.primaryFilters.contains(store.selectedWalletStatus)
            ? Self.primaryFilters
            : Self.primaryFilters + [store.selectedWalletStatus]

        if store.benefitsDisplayMode == .byStatus {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(filters) { filter in
                        let on = store.selectedWalletStatus == filter
                        let showBadge = filter == .claimable || filter == .available || filter == .promised
                        let count = showBadge ? store.benefitStatusCount(filter) : 0
                        benefitFilterPill(filter: filter, count: count, isSelected: on)
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
        }
    }

    private func benefitFilterPill(filter: WalletStatusFilter, count: Int, isSelected: Bool) -> some View {
        Button {
            store.selectedWalletStatus = filter
        } label: {
            HStack(spacing: 3) {
                Text(filter.title)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.9 : 0.72)
                }
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(isSelected ? Color.white : DRColor.ink)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
            .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("benefits.filter.\(filter.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Compact Wallet row matching `Wallet.dc.html` (`30×30 r:8` soft-blue symbol box, status pill, bold trailing value).
public struct WalletEntitlementRowView: View {
    let row: WalletEntitlementRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenAirlineMember: ((String) -> Void)?
    let primaryCardLast4: String?

    @State private var confirmMarkUsed = false
    @State private var confirmDelete = false
    @State private var showCredentialSheet = false

    public init(
        row: WalletEntitlementRow,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenAirlineMember: ((String) -> Void)? = nil,
        primaryCardLast4: String? = nil
    ) {
        self.row = row
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenAirlineMember = onOpenAirlineMember
        self.primaryCardLast4 = primaryCardLast4
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 11) {
            symbolBox

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.entitlement.title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if row.entitlement.muted {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 10))
                            .foregroundStyle(DRColor.dim)
                    }
                }

                let expiringBatch = earliestAirlineExpiringBatch
                let isDepletedPool = isDepletedAllowancePool(row.entitlement, balance: row.balance)
                HStack(spacing: 6) {
                    if row.entitlement.family == .pointsMilesAccount && row.entitlement.airlineMetadata.sessionNeedsReauth {
                        SemanticTag("需重新登录", tone: .warning)
                    } else if let batch = expiringBatch, batch.daysRemaining <= 60 {
                        let urgencyLabel = batch.daysRemaining == 0
                            ? "今天到期"
                            : (batch.daysRemaining <= 30 ? "\(batch.daysRemaining) 天后" : "即将到期")
                        SemanticTag(urgencyLabel, tone: .warning)
                    } else if isDepletedPool {
                        SemanticTag("已用完", tone: .neutral)
                    } else if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
                        SemanticTag("共享", tone: .accent)
                    } else {
                        EntitlementStateBadge(state: row.entitlement.state)
                    }

                    if let desc = subtitleLine(expiringBatch: expiringBatch) {
                        Text(desc)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let compactValue = compactTrailingValue {
                let isDepletedTrailing = isDepletedAllowancePool(row.entitlement, balance: row.balance)
                Text(compactValue)
                    .font(DRFont.rowTitle.weight(.bold))
                    .foregroundStyle(isDepletedTrailing ? DRColor.dim : DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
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
        .onTapGesture { onSelect?() }
        .contextMenu {
            if let store {
                let entitlement = row.entitlement
                if canMarkWalletVoucherUsed(entitlement) {
                    if entitlement.credentialCode != nil {
                        Button { showCredentialSheet = true } label: { Label("查看券码", systemImage: "qrcode") }
                    }
                    Button { confirmMarkUsed = true } label: { Label("标记已用…", systemImage: "checkmark.circle") }
                }

                if canToggleWalletMute(entitlement) {
                    Button {
                        performWalletRowWrite(store) { try store.toggleEntitlementMute(id: entitlement.id) }
                    } label: {
                        Label(entitlement.muted ? "开启到期提醒" : "关闭到期提醒", systemImage: entitlement.muted ? "bell" : "bell.slash")
                    }
                }

                if canMarkWalletVoucherUsed(entitlement) || canToggleWalletMute(entitlement) {
                    if entitlement.family != .pointsMilesAccount || onOpenAirlineMember != nil { Divider() }
                }
                if entitlement.family == .pointsMilesAccount {
                    if let onOpenAirlineMember {
                        Button {
                            onOpenAirlineMember(entitlement.id)
                        } label: {
                            Label("会员账户", systemImage: "person.crop.circle")
                        }
                    }
                } else {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("移入回收站…", systemImage: "trash")
                    }
                }
            }
        }
        .sheet(isPresented: $showCredentialSheet) {
            if let store, let code = row.entitlement.credentialCode {
                VoucherCredentialSheet(store: store, entitlement: row.entitlement, code: code)
            }
        }
        .confirmationDialog("确认标记为已使用？", isPresented: $confirmMarkUsed, titleVisibility: .visible) {
            if let store {
                Button("确认已使用", role: .destructive) {
                    performWalletRowWrite(store) { _ = try store.markVoucherUsed(entitlementId: row.entitlement.id) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(row.entitlement.title)
        }
        .confirmationDialog("移入回收站？", isPresented: $confirmDelete, titleVisibility: .visible) {
            if let store {
                Button("移入回收站", role: .destructive) {
                    performWalletRowWrite(store) { _ = try store.softDeleteEntitlement(id: row.entitlement.id) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(row.entitlement.title) · 将保留 30 天，可在回收站恢复。")
        }
    }

    private var formattedRowValue: String {
        if let balance = row.balance {
            if row.entitlement.family == .pointsMilesAccount && balance.unit == .miles {
                return balance.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            }
            return formattedGroupedQuantity(balance)
        }
        let raw = row.displayValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.entitlement.family == .pointsMilesAccount {
            return raw
                .replacingOccurrences(of: " 里程", with: "")
                .replacingOccurrences(of: "里程", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }

    private var compactTrailingValue: String? {
        let value = formattedRowValue
        guard !value.isEmpty, value.count <= 14 else { return nil }
        return value
    }

    private var earliestAirlineExpiringBatch: (quantity: ScaledQuantity, date: CivilDate, daysRemaining: Int)? {
        guard row.entitlement.family == .pointsMilesAccount else { return nil }
        let meta = row.entitlement.airlineMetadata
        guard !meta.sessionNeedsReauth,
              !meta.redeemableBatchesPendingVerification,
              !row.entitlement.hasDisprovedRedeemableExpiryBatches else {
            return nil
        }
        let today = store?.referenceDate ?? CalendarPlanner.civilDate(of: Date(), in: .current)
        let candidates: [(ScaledQuantity, CivilDate, Int)] = row.entitlement.buckets.compactMap { bucket in
            guard bucket.kind == .redeemableExpiry,
                  bucket.quantity.minorUnits > 0,
                  let expDate = bucket.expiresAt,
                  let days = civilDayDistance(from: today, to: expDate),
                  days >= 0 else {
                return nil
            }
            return (bucket.quantity, expDate, days)
        }
        guard let earliestDate = candidates.map(\.1).min() else { return nil }
        let totalMinorUnits = candidates
            .filter { $0.1 == earliestDate }
            .reduce(Int64(0)) { $0 + $1.0.minorUnits }
        let days = candidates.first(where: { $0.1 == earliestDate })?.2 ?? 0
        return (ScaledQuantity(minorUnits: totalMinorUnits, unit: .miles), earliestDate, days)
    }

    private func performWalletRowWrite(_ store: WorkspaceStore, write: () throws -> Void) {
        do {
            try write()
            store.scheduleNotificationReconcile()
        } catch {
            store.showToast(error.localizedDescription)
        }
    }

    private var symbolBox: some View {
        let symbol: String = {
            switch row.entitlement.family {
            case .allowancePool: return "square.3.layers.3d"
            case .voucherInstance: return row.entitlement.state == .promised ? "gift" : "ticket"
            case .pointsMilesAccount: return "airplane"
            case .membershipStatus: return "person.crop.circle"
            case .standingPrivilege: return "creditcard"
            case .recurringClaimRight: return "gift"
            }
        }()
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(DRColor.accent)
            .frame(width: 30, height: 30)
            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func subtitleLine(expiringBatch: (quantity: ScaledQuantity, date: CivilDate, daysRemaining: Int)?) -> String? {
        if row.sharedCardCount > 1 {
            let primaryId = row.entitlement.linkedHoldingIds.first
            if row.contextHoldingId == nil || row.contextHoldingId == primaryId {
                return "\(row.sharedCardCount) 张卡共享"
            }
            let resolvedLast4 = primaryCardLast4
                ?? primaryId.flatMap { id in store?.holdings.first(where: { $0.id == id })?.last4 }
            if let last4 = resolvedLast4, !last4.isEmpty {
                return "与 ··\(last4) 共享"
            }
            return "与主卡共享"
        }
        if let batch = expiringBatch {
            let amount = batch.quantity.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            return "\(amount) 里程 \(batch.date.month)月\(batch.date.day)日 到期"
        }
        if let expiry = row.expiryDisplay, !expiry.isEmpty {
            return expiry
        }
        if let latest = row.latestChangeText, !latest.isEmpty {
            return latest
        }
        return nil
    }
}

/// Strictly dated row for Wallet `按到期` view matching `WalletExpiry.dc.html`.
public struct WalletExpiryRowView: View {
    let row: WalletExpiryRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenAirlineMember: ((AirlineEventIdentity) -> Void)?
    let onEditHolding: ((HoldingRecord) -> Void)?

    public init(
        row: WalletExpiryRow,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenAirlineMember: ((AirlineEventIdentity) -> Void)? = nil,
        onEditHolding: ((HoldingRecord) -> Void)? = nil
    ) {
        self.row = row
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenAirlineMember = onOpenAirlineMember
        self.onEditHolding = onEditHolding
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 11) {
            IssuerMarkView(issuer: row.issuer, size: 30, cornerRadius: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(expiryTitle)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)

                Text(expirySubtitle)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !expiryAmount.isEmpty {
                Text(expiryAmount)
                    .font(DRFont.rowTitle.weight(.bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(0.8)
            }
        }
        .padding(.horizontal, 12)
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
        .onTapGesture { onSelect?() }
        .contextMenu {
            if let store {
                if case .cardAnnualFee(let holding, _) = row.source {
                    Button {
                        do {
                            try store.toggleCardAnnualFeeWaived(holdingId: holding.id)
                        } catch {
                            store.showToast(error.localizedDescription)
                        }
                    } label: {
                        Label("标记本轮已免年费", systemImage: "checkmark.circle")
                    }
                    Button {
                        do {
                            try store.toggleCardAnnualFeeReminderMute(holdingId: holding.id)
                        } catch {
                            store.showToast(error.localizedDescription)
                        }
                    } label: {
                        Label(row.isMuted ? "开启年费提醒" : "关闭年费提醒", systemImage: row.isMuted ? "bell" : "bell.slash")
                    }
                    if let onEditHolding {
                        Divider()
                        Button {
                            onEditHolding(holding)
                        } label: {
                            Label("编辑卡片资料…", systemImage: "pencil")
                        }
                    }
                } else if case .cardRepayment(let holding, _) = row.source {
                    Button {
                        do {
                            try store.toggleCardRepaymentPaid(holdingId: holding.id)
                        } catch {
                            store.showToast(error.localizedDescription)
                        }
                    } label: {
                        Label("标记本期账单已还清", systemImage: "checkmark.circle")
                    }
                    Button {
                        do {
                            try store.toggleCardRepaymentReminderMute(holdingId: holding.id)
                        } catch {
                            store.showToast(error.localizedDescription)
                        }
                    } label: {
                        Label(row.isMuted ? "开启还款提醒" : "关闭还款提醒", systemImage: row.isMuted ? "bell" : "bell.slash")
                    }
                    if let onEditHolding {
                        Divider()
                        Button {
                            onEditHolding(holding)
                        } label: {
                            Label("编辑卡片资料…", systemImage: "pencil")
                        }
                    }
                } else {
                    if case .airlineValidity(let event) = row.source, let onOpenAirlineMember {
                        Button {
                            onOpenAirlineMember(event.identity)
                        } label: {
                            Label("查看会籍到期明细", systemImage: "person.crop.circle")
                        }
                    }
                    if let state = row.state, [.available, .claimable, .promised].contains(state) {
                        Button {
                            do {
                                try store.toggleEntitlementMute(id: row.entitlementID)
                                store.scheduleNotificationReconcile()
                            } catch {
                                store.showToast(error.localizedDescription)
                            }
                        } label: {
                            Label(row.isMuted ? "开启到期提醒" : "关闭到期提醒", systemImage: row.isMuted ? "bell" : "bell.slash")
                        }
                    }
                }
            }
        }
    }

    private var expiryTitle: String {
        if case .airlineValidity(let event) = row.source {
            if event.kind == .redeemableExpiry {
                return event.isRollingActivityExpiry ? "里程滚动保活截止日" : "可兑换里程到期"
            }
            return "定级里程与航段 · 本期考核截止"
        }
        if case .cardAnnualFee = row.source {
            return row.title
        }
        if case .cardRepayment = row.source {
            return row.title
        }
        if row.state == .claimable && !row.title.hasSuffix("领取截止") {
            return "\(row.title) · 领取截止"
        }
        return row.title
    }

    private var expirySubtitle: String {
        if case .airlineValidity(let event) = row.source {
            if event.kind == .redeemableExpiry {
                if let hint = event.rollingKeepAliveHint {
                    return "\(event.accountTitle) · \(hint)"
                }
                return "\(event.accountTitle) · 官方批次"
            }
            return "\(event.accountTitle) · 合并为 1 项"
        }
        if case .cardAnnualFee(let holding, _) = row.source {
            var parts: [String] = []
            if let waiver = holding.annualFee?.formattedWaiverSummary, !waiver.isEmpty {
                parts.append(waiver)
            } else {
                parts.append(IssuerRegistry.canonicalName(for: holding.institution))
            }
            parts.append("本轮未免")
            if row.isMuted {
                parts.append("提醒关")
            }
            return parts.joined(separator: " · ")
        }
        if case .cardRepayment(let holding, _) = row.source {
            var parts: [String] = []
            if let cycle = holding.billingCycle {
                parts.append(cycle.formattedRuleSummary)
            } else {
                parts.append(IssuerRegistry.canonicalName(for: holding.institution))
            }
            if row.isMuted {
                parts.append("提醒关")
            }
            return parts.joined(separator: " · ")
        }
        let cardLabel: String = {
            if case .entitlement(let ent) = row.source {
                let linkedIDs = ent.linkedHoldingIds
                if linkedIDs.isEmpty { return "独立权益" }
                if linkedIDs.count > 1 {
                    return "\(linkedIDs.count) 张卡共享"
                }
                if let firstID = linkedIDs.first,
                   let card = store?.holdings.first(where: { $0.id == firstID }) {
                    return "\(card.name)\(card.last4.map { " ··\($0)" } ?? "")"
                }
            }
            return row.issuer
        }()
        var parts: [String] = [cardLabel]
        if let st = row.state {
            parts.append(walletStateLabel(st))
        }
        if row.isMuted {
            parts.append("提醒关")
        }
        return parts.joined(separator: " · ")
    }

    private var expiryAmount: String {
        guard case .airlineValidity(let event) = row.source else {
            return conciseExpiryDetail(row.detail)
        }
        if let miles = event.redeemableMiles { return formattedGroupedQuantity(miles) }
        let milesText = event.qualifyingMilesRolloff.map {
            $0.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
        }
        let segmentsText = event.qualifyingSegmentsRolloff.map {
            "\($0.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))) 段"
        }
        switch (milesText, segmentsText) {
        case let (m?, s?): return "\(m) · \(s)"
        case let (m?, nil): return m
        case let (nil, s?): return s
        case (nil, nil): return ""
        }
    }

    private static let conciseExpiryRegex = try! NSRegularExpression(
        pattern: #"^((?:¥|\$|HK\$)\s*\d[\d,]*(?:\.\d+)?(?![\d.])|\d[\d,]*(?:\.\d+)?\s*(?:次|点|元|里程|航段|段|折|%|张|份|杯|晚|间|年|月))(?:\s+\S+|[^\d.,\s]\S*)+$"#
    )

    private static let cjkUnitSpacingRegex = try! NSRegularExpression(
        pattern: #"(\d)(点|次|里程|航段|段|张|份|杯|晚|间)"#
    )

    private func conciseExpiryDetail(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Require a non-digit boundary after the amount so standalone amounts like "¥25" never backtrack.
        let ns = trimmed as NSString
        let extracted: String
        if let match = Self.conciseExpiryRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
            extracted = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        } else {
            extracted = trimmed
        }
        let exNS = extracted as NSString
        return Self.cjkUnitSpacingRegex.stringByReplacingMatches(
            in: extracted,
            range: NSRange(location: 0, length: exNS.length),
            withTemplate: "$1 $2"
        )
    }
}

/// Opaque Editorial Wallet Detail view matching `Wallet.dc.html` & `WalletExpiry.dc.html`.
/// Primary item actions (`校准余额` / `记录使用` / `标记已用…` / `查看券码`) live in the detail toolbar.
public struct WalletDetailView: View {
    let store: WorkspaceStore
    let entitlementId: String
    let contextHoldingId: String?
    let onEditHolding: ((HoldingRecord) -> Void)?
    let onOpenAirlineMember: ((String) -> Void)?
    let onRefreshAirline: ((String) -> Void)?
    let onReauthenticateAirline: ((String) -> Void)?
    let onReturnToCard: (() -> Void)?
    let ui: PreviewUIActions?
    @Environment(\.isCompactDetail) private var envIsCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredCompact = false

    private var isCompact: Bool { envIsCompact || measuredCompact }

    @State private var showDeductionSheet = false
    @State private var showCalibrationSheet = false
    @State private var showRollingBatchSheet = false
    @State private var showLedgerInline = true
    @State private var showCredentialSheet = false
    @State private var showDeliverySheet = false
    @State private var revealVoucherCode = false
    @State private var confirmClaim = false
    @State private var confirmMarkUsed = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    public init(
        store: WorkspaceStore,
        entitlementId: String,
        contextHoldingId: String?,
        onEditHolding: ((HoldingRecord) -> Void)? = nil,
        onOpenAirlineMember: ((String) -> Void)? = nil,
        onRefreshAirline: ((String) -> Void)? = nil,
        onReauthenticateAirline: ((String) -> Void)? = nil,
        onReturnToCard: (() -> Void)? = nil,
        ui: PreviewUIActions? = nil
    ) {
        self.store = store
        self.entitlementId = entitlementId
        self.contextHoldingId = contextHoldingId
        self.onEditHolding = onEditHolding
        self.onOpenAirlineMember = onOpenAirlineMember
        self.onRefreshAirline = onRefreshAirline
        self.onReauthenticateAirline = onReauthenticateAirline
        self.onReturnToCard = onReturnToCard
        self.ui = ui
    }

    public var body: some View {
        let compact = envIsCompact || measuredCompact
        Group {
            if let detail = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: contextHoldingId) {
                let isStaleAirline = detail.entitlement.family == .pointsMilesAccount
                    && detail.entitlement.airlineMetadata.sessionNeedsReauth

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let onReturnToCard,
                           let cid = contextHoldingId,
                           let card = store.holdings.first(where: { $0.id == cid }) {
                            Button {
                                onReturnToCard()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("返回 \(card.name)\(card.last4.map { " ··\($0)" } ?? "")")
                                        .font(DRFont.footnoteStrong)
                                }
                                .foregroundStyle(DRColor.ink)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(DRColor.hover, in: Capsule())
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        detailHeader(detail, isStaleAirline: isStaleAirline)

                        heroValueBlock(detail, isStaleAirline: isStaleAirline)

                        if detail.entitlement.family == .allowancePool {
                            sharedPoolBody(detail, compact: compact)
                        } else if detail.entitlement.family == .voucherInstance {
                            voucherBody(detail)
                        } else if detail.entitlement.family == .pointsMilesAccount {
                            airlineBody(detail)
                        } else {
                            genericEntitlementBody(detail)
                        }

                        if canToggleWalletMute(detail.entitlement)
                            && !isDepletedAllowancePool(detail.entitlement, balance: detail.remainingBalance) {
                            expiryReminderRow(detail.entitlement)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 36)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drStableLegacyScrollbar()
                }
                .drStableDetailScroll(resetID: "\(entitlementId)|\(contextHoldingId ?? "")")
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
                .onChange(of: entitlementId) { _, _ in
                    revealVoucherCode = false
                }
                .background(DRColor.paper)
                .onChange(of: ui?.detailActionTrigger) { _, _ in
                    guard let action = ui?.pendingDetailAction else { return }
                    switch action {
                    case .walletCalibrate(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        showCalibrationSheet = true
                    case .walletDeduct(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        showDeductionSheet = true
                    case .walletCredential(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        showCredentialSheet = true
                    case .walletMarkUsed(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        confirmMarkUsed = true
                    case .walletDelivery(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        showDeliverySheet = true
                    case .walletClaim(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        confirmClaim = true
                    case .walletDelete(let id) where id == entitlementId:
                        ui?.pendingDetailAction = nil
                        confirmDelete = true
                    default:
                        break
                    }
                }
                .sheet(isPresented: $showDeductionSheet) {
                    PoolDeductionSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showCalibrationSheet) {
                    BalanceCalibrationSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showRollingBatchSheet) {
                    RollingBatchGrantSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showCredentialSheet) {
                    if let code = detail.entitlement.credentialCode {
                        VoucherCredentialSheet(store: store, entitlement: detail.entitlement, code: code)
                    }
                }
                .sheet(isPresented: $showDeliverySheet) {
                    ManualDeliverySheet(store: store, entitlement: detail.entitlement)
                }
                .confirmationDialog("确认已领取？", isPresented: $confirmClaim, titleVisibility: .visible) {
                    Button("确认领取") {
                        performWalletWrite {
                            try store.recordManualClaim(entitlementId: detail.id, expectedPayoutDeadline: nil)
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(detail.entitlement.title)
                }
                .confirmationDialog("确认标记为已使用？", isPresented: $confirmMarkUsed, titleVisibility: .visible) {
                    Button("确认已使用", role: .destructive) {
                        performWalletWrite { _ = try store.markVoucherUsed(entitlementId: detail.id) }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(detail.entitlement.title)
                }
                .confirmationDialog(
                    detail.entitlement.family == .pointsMilesAccount ? "移除航司会员账户？" : "移入回收站？",
                    isPresented: $confirmDelete,
                    titleVisibility: .visible
                ) {
                    if detail.entitlement.family == .pointsMilesAccount {
                        Button("移入回收站并清除登录态", role: .destructive) {
                            Task {
                                do {
                                    try await store.deleteAirlineAccount(entitlementId: detail.id)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        }
                    } else {
                        Button("移入回收站", role: .destructive) {
                            performWalletWrite { _ = try store.softDeleteEntitlement(id: detail.id) }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    if detail.entitlement.family == .pointsMilesAccount {
                        Text("\(detail.entitlement.title) · 会籍与里程账户将成对移入回收站（30 天内可恢复），并立即清除本机钥匙串登录凭证。")
                    } else {
                        Text("\(detail.entitlement.title) · 将保留 30 天，可在回收站恢复。")
                    }
                }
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

    // MARK: - Header & Hero

    @ViewBuilder
    private func detailHeader(_ detail: EntitlementDetailProjection, isStaleAirline: Bool) -> some View {
        let ent = detail.entitlement
        if ent.family == .allowancePool {
            let expiryPart = ent.expiresAt.map { "有效至 \(walletDateDisplay($0, referenceYear: store.referenceDate.year))" } ?? "无到期日"
            let periodPart = ent.periodKey.flatMap(walletPeriodDisplay)
            let periodSubtitle = [periodPart, expiryPart].compactMap { $0 }.joined(separator: " · ")
            RecordIdentityHeaderView(
                issuer: "共享权益池 · \(IssuerRegistry.canonicalName(for: ent.issuer))",
                subtitle: periodSubtitle,
                leading: {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(DRColor.accent)
                        .frame(width: 40, height: 40)
                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            )
        } else if ent.family == .voucherInstance, let primaryCard = detail.linkedHoldings.first {
            let cardLabel = "\(primaryCard.name)\(primaryCard.last4.map { " ··\($0)" } ?? "")"
            RecordIdentityHeaderView(
                issuer: cardLabel,
                subtitle: "\(IssuerRegistry.canonicalName(for: ent.issuer)) · 单张券",
                onTapIssuer: {
                    if let onEditHolding {
                        onEditHolding(primaryCard)
                    } else {
                        store.openInstitution(IssuerRegistry.canonicalKey(for: ent.issuer))
                    }
                },
                leading: {
                    IssuerMarkView(issuer: ent.issuer, size: 40, cornerRadius: 10)
                }
            )
        } else if ent.family == .pointsMilesAccount {
            RecordIdentityHeaderView(
                issuer: AirlineMileageCatalog.displayName(for: ent.issuer),
                subtitle: walletFamilyDisplay(ent.family),
                onTapIssuer: {
                    store.openInstitution(IssuerRegistry.canonicalKey(for: ent.issuer))
                },
                leading: {
                    IssuerMarkView(issuer: ent.issuer, size: 40, cornerRadius: 10)
                }
            )
        } else {
            RecordIdentityHeaderView(
                issuer: IssuerRegistry.canonicalName(for: ent.issuer),
                subtitle: walletFamilyDisplay(ent.family),
                onTapIssuer: {
                    store.openInstitution(IssuerRegistry.canonicalKey(for: ent.issuer))
                }
            )
        }
    }

    private func heroValueBlock(_ detail: EntitlementDetailProjection, isStaleAirline: Bool) -> some View {
        let ent = detail.entitlement
        let parts = heroNumberAndUnit(detail)
        let trimmedTitle = ent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStructuredBalance = (ent.family == .allowancePool || ent.family == .pointsMilesAccount) && detail.remainingBalance != nil
        let isShortDistinctMetric = !parts.number.isEmpty
            && parts.number.count <= 14
            && !parts.number.contains("\n")
            && parts.number != trimmedTitle
        let showBigMetric = hasStructuredBalance || isShortDistinctMetric

        return VStack(alignment: .leading, spacing: showBigMetric ? 4 : 8) {
            if showBigMetric {
                Text(ent.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DRColor.ink)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(parts.number)
                        .accessibilityIdentifier("wallet.detail.balance")
                        .font(DRFont.heroMetric)
                        .tracking(-1)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()

                    if let unit = parts.unit {
                        Text(unit)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(DRColor.ink)
                    }

                    Group {
                        if isStaleAirline {
                            SemanticTag("需重新登录", tone: .warning)
                        } else if isDepletedAllowancePool(ent, balance: detail.remainingBalance) {
                            SemanticTag("已用完", tone: .neutral)
                        } else {
                            EntitlementStateBadge(state: ent.state)
                        }
                    }
                    .padding(.leading, 4)
                }
            } else {
                Text(trimmedTitle.isEmpty ? parts.number : trimmedTitle)
                    .accessibilityIdentifier("wallet.detail.balance")
                    .font(DRFont.detailTitle)
                    .foregroundStyle(DRColor.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if isStaleAirline {
                        SemanticTag("需重新登录", tone: .warning)
                    } else if isDepletedAllowancePool(ent, balance: detail.remainingBalance) {
                        SemanticTag("已用完", tone: .neutral)
                    } else {
                        EntitlementStateBadge(state: ent.state)
                    }
                }

                if !parts.number.isEmpty && parts.number != trimmedTitle && !trimmedTitle.contains(parts.number) {
                    Text(parts.number)
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func heroNumberAndUnit(_ detail: EntitlementDetailProjection) -> (number: String, unit: String?) {
        let ent = detail.entitlement
        if ent.family == .allowancePool || ent.family == .pointsMilesAccount, let rem = detail.remainingBalance {
            let numStr = rem.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            let unitStr: String? = switch rem.unit {
            case .count: "次"
            case .points: "点"
            case .miles: "里程"
            case .cny: nil
            case .usd: nil
            case .hkd: nil
            case .percent: "%"
            }
            if rem.unit == .cny { return ("¥\(numStr)", nil) }
            if rem.unit == .usd { return ("$\(numStr)", nil) }
            if rem.unit == .hkd { return ("HK$\(numStr)", nil) }
            return (numStr, unitStr)
        }
        return (ent.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }

    // MARK: - Shared Allowance Pool Body (Wallet.dc.html)

    @ViewBuilder
    private func sharedPoolBody(_ detail: EntitlementDetailProjection, compact: Bool) -> some View {
        if detail.entitlement.usesRollingBatches {
            rollingBatchesCard(detail)
        }

        if !detail.linkedHoldings.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text("\(detail.linkedHoldings.count) 张卡共享此池")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ForEach(Array(detail.linkedHoldings.enumerated()), id: \.element.id) { idx, holding in
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    WalletSharedHoldingRow(
                        holding: holding,
                        roleLabel: idx == 0 ? "主卡" : "共享",
                        onTap: onEditHolding.map { handler in { handler(holding) } }
                    )
                }
            }
            .drElevatedCard(cornerRadius: 14)
        }

        // Inline Balance Ledger Table (Handoff §5.5 & Wallet.dc.html)
        if !detail.activeLogs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("余额变动")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Button(showLedgerInline ? "收起" : "展开") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            showLedgerInline.toggle()
                        }
                    }
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }

                if showLedgerInline {
                    let ledgerRows = computeLedgerRows(detail.activeLogs)
                    if compact {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(ledgerRows.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Rectangle().fill(DRColor.line).frame(height: 1)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(shortLedgerDate(item.entry.effectiveAt))
                                            .font(DRFont.footnote)
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(item.deltaText)
                                            .font(DRFont.bodyStrong)
                                            .foregroundStyle(item.isPositive ? DRColor.good : DRColor.ink)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                        Text("余 \(item.runningBalanceText)")
                                            .font(DRFont.footnote)
                                            .foregroundStyle(DRColor.ink)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                    }
                                    Text(logKindTitle(item.entry))
                                        .font(DRFont.footnote)
                                        .foregroundStyle(DRColor.dim)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                            }
                        }
                        .drElevatedCard(cornerRadius: 14)
                    } else {
                        let colSpacing: CGFloat = 16
                        let dateWidth: CGFloat = 80
                        let deltaWidth: CGFloat = 60
                        let balanceWidth: CGFloat = 64
                        let basisLeadingPadding: CGFloat = 8

                        LazyVStack(spacing: 0) {
                            // Header row
                            HStack(spacing: colSpacing) {
                                Text("日期")
                                    .frame(width: dateWidth, alignment: .leading)
                                Text("变动")
                                    .frame(width: deltaWidth, alignment: .trailing)
                                Text("余额")
                                    .frame(width: balanceWidth, alignment: .trailing)
                                Text("依据")
                                    .padding(.leading, basisLeadingPadding)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)

                            ForEach(Array(ledgerRows.enumerated()), id: \.element.id) { _, item in
                                Rectangle().fill(DRColor.line).frame(height: 1)
                                HStack(alignment: .firstTextBaseline, spacing: colSpacing) {
                                    Text(shortLedgerDate(item.entry.effectiveAt))
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .frame(width: dateWidth, alignment: .leading)
                                    Text(item.deltaText)
                                        .font(DRFont.bodyStrong)
                                        .foregroundStyle(item.isPositive ? DRColor.good : DRColor.ink)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .frame(width: deltaWidth, alignment: .trailing)
                                    Text(item.runningBalanceText)
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .frame(width: balanceWidth, alignment: .trailing)
                                    Text(logKindTitle(item.entry))
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(2)
                                        .padding(.leading, basisLeadingPadding)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(DRFont.body)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                            }
                        }
                        .drElevatedCard(cornerRadius: 14)
                    }
                }
            }
        }
    }

    // MARK: - Single Voucher Body (WalletExpiry.dc.html)

    @ViewBuilder
    private func voucherBody(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        let expiryRaw = ent.state == .promised ? ent.expectedPayoutDeadline : ent.expiresAt
        let expiryFormatted = expiryRaw.map { walletDateDisplay($0, referenceYear: store.referenceDate.year) } ?? "无到期日"
        let remaining = expiryRaw.flatMap { walletRemainingDays($0, today: store.referenceDate) }

        // 2x2 Metadata Grid matching WalletExpiry.dc.html
        VStack(spacing: 0) {
            let row1 = isCompact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row1 {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ent.state == .promised ? "最晚发放" : "到期")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    HStack(spacing: 4) {
                        Text(expiryFormatted)
                            .foregroundStyle(DRColor.ink)
                        if let remaining {
                            Text("·")
                                .foregroundStyle(DRColor.dim)
                            Text(remaining.text)
                                .foregroundStyle(remaining.isUrgent ? DRColor.gold : DRColor.dim)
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
                    if ent.state == .promised {
                        let payoutRaw = ent.expectedPayoutDeadline ?? ent.rewardMetadata.estimatedPayoutDate
                        let payoutText = payoutRaw.map { "\(walletDateDisplay($0, referenceYear: store.referenceDate.year))（仅供参考）" } ?? "待定（仅供参考）"
                        Text("预计发放")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        Text(payoutText)
                            .font(DRFont.subheadlineStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                    } else {
                        Text("可用时间")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        Text("\(shortLedgerDate(ent.createdAt))起")
                            .font(DRFont.subheadlineStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            let row2 = isCompact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row2 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("使用门槛")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(voucherUsageThreshold(for: detail))
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !isCompact { Rectangle().fill(DRColor.line).frame(width: 1) }
                else { Rectangle().fill(DRColor.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 4) {
                    Text("来源")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    if let offerId = ent.linkedOfferId, let offerTitle = detail.linkedOfferTitle {
                        Button(offerTitle) {
                            if store.trackedCampaign(offerId: offerId) != nil {
                                store.openTrackedOffer(id: offerId, fromTitle: "卡包")
                            } else {
                                store.openOffer(id: offerId, fromTitle: "卡包")
                            }
                        }
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.accent)
                        .buttonStyle(.plain)
                        .lineLimit(1)
                    } else {
                        Text("手动记录")
                            .font(DRFont.subheadlineStrong)
                            .foregroundStyle(DRColor.ink)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .drElevatedCard(cornerRadius: 14)

        // Masked Voucher Code Card matching WalletExpiry.dc.html
        if let code = ent.credentialCode, !code.isEmpty {
            let codeBlock = VStack(alignment: .leading, spacing: 4) {
                Text("券码")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                Text(revealVoucherCode ? code : maskVoucherCode(code))
                    .font(DRFont.code)
                    .tracking(1.0)
                    .foregroundStyle(DRColor.ink)
                    .textSelection(.enabled)
            }
            let codeActions = HStack(spacing: 8) {
                Button(revealVoucherCode ? "隐藏" : "显示") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                        revealVoucherCode.toggle()
                    }
                }
                .buttonStyle(.drCompactNeutral)

                Button {
                    copyTextToPasteboard(code)
                    store.showToast("已复制券码")
                } label: {
                    Label("复制券码", systemImage: "doc.on.doc")
                }
                .buttonStyle(DRElevatedAccentCapsuleButtonStyle())
            }

            Group {
                if isCompact {
                    VStack(alignment: .leading, spacing: 10) {
                        codeBlock
                        codeActions
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 12) {
                        codeBlock
                        Spacer(minLength: 4)
                        codeActions
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .drElevatedCard(cornerRadius: 14)
        }

        if let pairing = ent.rewardMetadata.pairing {
            VStack(alignment: .leading, spacing: 8) {
                Text("核对券码")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Menu("确认本券对应的码") {
                    ForEach(pairing.codes, id: \.self) { code in
                        Button(code) {
                            performWalletWrite { try store.pairVoucherCode(code, basedOn: ent) }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 14)
        }
    }

    // MARK: - Airline & Generic Bodies

    @ViewBuilder
    private func airlineBody(_ detail: EntitlementDetailProjection) -> some View {
        let meta = detail.entitlement.airlineMetadata
        let preset = AirlineMileageCatalog.preset(for: detail.entitlement.issuer)
        if meta.sessionNeedsReauth {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DRColor.gold)
                Text("官方登录已失效 · 当前为历史快照")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.gold)
                Spacer(minLength: 6)
                if let onReauthenticateAirline {
                    Button("重新登录…") { onReauthenticateAirline(detail.id) }
                        .buttonStyle(.drCompactPrimary)
                } else if let onOpenAirlineMember {
                    Button("查看账户") { onOpenAirlineMember(detail.id) }
                        .buttonStyle(.drCompactNeutral)
                }
            }
            .padding(14)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let preset {
                airlineExpiryRuleRow(preset)
                    .drElevatedCard(cornerRadius: 14)
            }
        } else {
            let events = store.airlineAccounts(forInstitutionKey: IssuerRegistry.canonicalKey(for: detail.entitlement.issuer))
                .first(where: { $0.id == detail.id })?.validityEvents ?? []
            if !events.isEmpty || meta.redeemableVerifiedAt != nil || preset != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("到期与考核日程")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    VStack(spacing: 0) {
                        if !events.isEmpty {
                            let hasCrossYearEvent = events.contains { $0.localDate.year != store.referenceDate.year }
                            let dateColWidth: CGFloat = hasCrossYearEvent ? 120 : 96
                            ForEach(Array(events.enumerated()), id: \.element.identity.stableID) { idx, ev in
                                HStack(spacing: 12) {
                                    Text(walletCivilDateDisplay(ev.localDate, referenceYear: store.referenceDate.year))
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .frame(minWidth: dateColWidth, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(airlineEventShortTitle(ev))
                                            .font(DRFont.bodyStrong)
                                            .foregroundStyle(DRColor.ink)
                                        if let sub = airlineEventSubtitle(ev) {
                                            Text(sub)
                                                .font(DRFont.footnote)
                                                .foregroundStyle(DRColor.dim)
                                                .monospacedDigit()
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                if idx < events.count - 1 {
                                    Rectangle().fill(DRColor.line).frame(height: 1)
                                }
                            }
                        } else if meta.redeemableVerifiedAt != nil {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DRColor.good)
                                Text("官网已核验 · 近期无即将到期里程")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                        if let preset {
                            if !events.isEmpty || meta.redeemableVerifiedAt != nil {
                                Rectangle().fill(DRColor.line).frame(height: 1)
                            }
                            airlineExpiryRuleRow(preset)
                        }
                    }
                    .drElevatedCard(cornerRadius: 14)
                }
            }
        }

        VStack(spacing: 0) {
            if let memberNo = meta.memberNumber, !memberNo.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("会员号")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 84, alignment: .leading)
                    Text(memberNo)
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        #if canImport(AppKit)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(memberNo, forType: .string)
                        #endif
                        store.showToast("已复制会员号 \(memberNo)")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DRColor.dim)
                    }
                    .buttonStyle(.plain)
                    .help("复制完整会员号")
                }
                .padding(.vertical, 10)
                Rectangle().fill(DRColor.line).frame(height: 1)
            }
            EditorialKVRow("会员等级", value: meta.eliteTier ?? "未记录")
            if let tierExpiry = meta.tierExpiresAt {
                EditorialKVRow("等级有效期", value: walletCivilDateDisplay(tierExpiry))
            }
            EditorialKVRow(
                "定级里程",
                value: formattedQualifyingMilesProgress(meta.qualifyingMiles, target: meta.qualifyingMilesTarget)
            )
            let hasSavedAutoLogin = store.hasSavedAirlineLoginAccount(detail.id)
            let hasLifetimeMiles = meta.lifetimeQualifyingMiles != nil
            EditorialKVRow(
                "定级航段",
                value: formattedQualifyingSegmentsProgress(meta.qualifyingSegments, target: meta.qualifyingSegmentsTarget),
                showBottomDivider: hasLifetimeMiles || meta.lastRefreshedAt != nil || hasSavedAutoLogin
            )
            if let lifetimeMiles = meta.lifetimeQualifyingMiles {
                EditorialKVRow(
                    "终身白金里程",
                    value: formattedGroupedQuantity(lifetimeMiles),
                    showBottomDivider: meta.lastRefreshedAt != nil || hasSavedAutoLogin
                )
            }
            if let refreshed = meta.lastRefreshedAt {
                EditorialKVRow(meta.sessionNeedsReauth ? "上次确认" : "官方刷新", value: walletDateDisplay(refreshed), showBottomDivider: hasSavedAutoLogin)
            }
            if hasSavedAutoLogin {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("自动登录")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 84, alignment: .leading)
                    Text("已存本机钥匙串")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.good)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("清除") {
                        Task {
                            await store.deleteSavedAirlineLoginAccount(
                                entitlementId: detail.id,
                                issuerName: detail.entitlement.issuer
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
                    .help("仅清除已保存的账号密码，不影响当前里程记录")
                }
                .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 16)
        .drElevatedCard(cornerRadius: 14)

        let earningCards = store.linkedAirlineEarningCards(forIssuer: detail.entitlement.issuer)
        if !earningCards.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("关联的累积信用卡")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                VStack(spacing: 0) {
                    ForEach(Array(earningCards.enumerated()), id: \.element.id) { idx, card in
                        Button {
                            store.openHolding(id: card.holding.id, fromTitle: "航司会籍")
                        } label: {
                            HStack(spacing: 10) {
                                IssuerMarkView(issuer: card.bankName, size: 24, cornerRadius: 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(card.bankName) · \(card.cardDisplayTitle)")
                                        .font(DRFont.bodyStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .lineLimit(1)
                                    Text(card.rateSummary)
                                        .font(DRFont.footnote)
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 6)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < earningCards.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .drElevatedCard(cornerRadius: 14)
            }
        }

        let mergedSMSAlerts = store.supersededSMSMileageAlerts(forIssuer: detail.entitlement.issuer)
        if !mergedSMSAlerts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.good)
                    Text("已归并 \(mergedSMSAlerts.count) 条短信到期提醒（以官网到期批次为准）")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)
                }
                VStack(spacing: 0) {
                    ForEach(Array(mergedSMSAlerts.enumerated()), id: \.element.id) { idx, alert in
                        HStack(spacing: 10) {
                            Text(alert.title)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            if let exp = alert.expiresAt {
                                Text(walletDateDisplay(exp, referenceYear: store.referenceDate.year))
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        if idx < mergedSMSAlerts.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .drElevatedCard(cornerRadius: 14)
            }
        }
    }

    private func airlineExpiryRuleRow(_ preset: AirlineMileageProgramPreset) -> some View {
        let isRolling = preset.expiryPolicy == .rollingActivity
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("到期规则")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
                Text(preset.expiryPolicyBadgeText)
                    .font(DRFont.captionStrong)
                    .foregroundStyle(isRolling ? DRColor.good : DRColor.dim)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (isRolling ? DRColor.good.opacity(0.12) : DRColor.line.opacity(0.65)),
                        in: Capsule()
                    )
                Spacer(minLength: 0)
            }
            Text(preset.keepAliveTip)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func formattedQualifyingMilesProgress(_ current: ScaledQuantity?, target: ScaledQuantity?) -> String {
        guard let current else { return "未刷新" }
        if let target, target.minorUnits > 0 {
            let cur = current.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            return "\(cur) / \(formattedGroupedQuantity(target))"
        }
        return formattedGroupedQuantity(current)
    }

    private func formattedQualifyingSegmentsProgress(_ current: ScaledQuantity?, target: ScaledQuantity?) -> String {
        guard let current else { return "未刷新" }
        if let target, target.minorUnits > 0 {
            let cur = current.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            return "\(cur) / \(formattedSegments(target))"
        }
        return formattedSegments(current)
    }

    @ViewBuilder
    private func genericEntitlementBody(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        VStack(spacing: 0) {
            EditorialKVRow("当前状态", value: walletStateLabel(ent.state))
            if ent.state == .promised, let payout = ent.expectedPayoutDeadline {
                EditorialKVRow("最晚发放", value: walletDateDisplay(payout, referenceYear: store.referenceDate.year))
            } else if let exp = ent.expiresAt {
                EditorialKVRow(ent.state == .claimable ? "领取期限" : "到期日", value: walletDateDisplay(exp, referenceYear: store.referenceDate.year))
            }
            if let offerTitle = detail.linkedOfferTitle {
                EditorialKVRow("所属活动", value: offerTitle, showBottomDivider: false)
            } else {
                EditorialKVRow("归属", value: detail.linkedHoldings.first?.name ?? "独立权益", showBottomDivider: false)
            }
        }
        .padding(.horizontal, 16)
        .drElevatedCard(cornerRadius: 14)

        if ent.state == .claimable, let rawURL = ent.entryURL, let url = URL(string: rawURL),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
            EntrySplitActionControl(
                entry: OfferEntry(label: "复制领取链接", kind: .url, value: rawURL, purpose: .claim),
                compact: true,
                onCopied: { message, link in store.showToast(message, openURL: link) }
            )
        }
    }

    private static let genericAudienceTerms: Set<String> = [
        "未记录", "所有客户", "全部客户", "新老客户", "所有持卡人", "全部持卡人", "不限客群", "不限"
    ]

    private func voucherUsageThreshold(for detail: EntitlementDetailProjection) -> String {
        if let offerId = detail.entitlement.linkedOfferId,
           let offerDetail = store.offerDetail(offerId: offerId) {
            let condition = offerDetail.conditionSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !condition.isEmpty, !Self.genericAudienceTerms.contains(condition) {
                return condition
            }
            let benefit = offerDetail.offer.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
            if !benefit.isEmpty, benefit != detail.entitlement.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines) {
                return benefit
            }
            if let notes = offerDetail.offer.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
               !notes.isEmpty {
                return notes
            }
        }
        return "详见活动说明"
    }

    private func expiryReminderRow(_ ent: EntitlementRecord) -> some View {
        let reminderTitle = ent.state == .promised ? "发放提醒" : "到期提醒"
        return HStack(spacing: 12) {
            Text("\(reminderTitle) · 提前 7 天、1 天")
                .font(DRFont.body)
                .foregroundStyle(DRColor.ink)
            Spacer()
            Toggle("", isOn: Binding(
                get: { !ent.muted },
                set: { _ in performWalletWrite { try store.toggleEntitlementMute(id: ent.id) } }
            ))
            .labelsHidden()
            .toggleStyle(.drGreenSwitch)
            .accessibilityLabel(reminderTitle)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .drElevatedCard(cornerRadius: 14)
    }

    private struct LedgerDisplayRow: Identifiable {
        let entry: EntitlementLogEntry
        let deltaText: String
        let runningBalanceText: String
        let isPositive: Bool
        var id: String { entry.id }
    }

    private func computeLedgerRows(_ descendingLogs: [EntitlementLogEntry]) -> [LedgerDisplayRow] {
        let chronological = Array(descendingLogs.reversed())
        var running: Int64 = 0
        var rows: [LedgerDisplayRow] = []
        for entry in chronological {
            switch entry.kind {
            case .balanceCheckpoint, .calibration:
                running = entry.deltaMinorUnits
            case .grant, .use:
                running += entry.deltaMinorUnits
            }
            let balQty = ScaledQuantity(minorUnits: max(0, running), unit: entry.unit)
            let balNum = balQty.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            let isPos = entry.kind == .grant || (entry.kind == .balanceCheckpoint && entry.deltaMinorUnits > 0)
            let deltaVal = ScaledQuantity(minorUnits: abs(entry.deltaMinorUnits), unit: entry.unit)
                .decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
            let deltaStr: String = switch entry.kind {
            case .grant: "+\(deltaVal)"
            case .use: "−\(deltaVal)"
            case .balanceCheckpoint: entry.deltaMinorUnits > 0 ? "+\(deltaVal)" : deltaVal
            case .calibration: deltaVal
            }
            rows.append(LedgerDisplayRow(entry: entry, deltaText: deltaStr, runningBalanceText: balNum, isPositive: isPos))
        }
        return rows.reversed()
    }

    private func maskVoucherCode(_ code: String) -> String {
        let parts = code.split(separator: "-")
        if parts.count >= 3 {
            return "\(parts.first!)-\(String(repeating: "•", count: max(4, parts[1].count)))-\(parts.last!)"
        }
        guard code.count > 6 else { return String(repeating: "•", count: code.count) }
        return "\(code.prefix(3))••••\(code.suffix(4))"
    }

    private func airlineEventShortTitle(_ event: AirlineValidityEvent) -> String {
        if event.kind == .redeemableExpiry {
            return event.isRollingActivityExpiry ? "滚动保活截止日" : "可兑换里程到期"
        }
        return event.hasEvaluationCutoff ? "本期考核截止" : "定级有效期变动"
    }

    private func airlineEventSubtitle(_ event: AirlineValidityEvent) -> String? {
        if event.kind == .redeemableExpiry {
            if let hint = event.rollingKeepAliveHint {
                if let miles = event.redeemableMiles {
                    return "\(formattedGroupedQuantity(miles)) · \(hint)"
                }
                return hint
            }
            return event.redeemableMiles.map { "\(formattedGroupedQuantity($0))到期" }
        }
        let parts = [
            event.qualifyingMilesRolloff.map { "定级里程 \(formattedGroupedQuantity($0))" },
            event.qualifyingSegmentsRolloff.map { "定级航段 \(formattedSegments($0))" }
        ].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "、") + "不再计入"
    }

    private func rollingBatchesCard(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        let today = store.referenceDate
        let resolved = ent.resolvedRollingBatches(asOf: today)
        let rule = ent.rewardMetadata.rollingExpiryRule

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("滚动到期批次")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    if let rule {
                        Text(rule.summaryText)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    showRollingBatchSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("录新批次")
                            .font(DRFont.captionStrong)
                    }
                    .foregroundStyle(DRColor.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DRColor.tint, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            if resolved.active.isEmpty && resolved.pending.isEmpty {
                Rectangle().fill(DRColor.line).frame(height: 1)
                Text("当前暂无可用或在途点数。本月在「本月刷卡任务」记录消费达标后会自动关联下月批次，也可点右上角手动录入。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }

            ForEach(Array(resolved.active.enumerated()), id: \.offset) { idx, batch in
                Rectangle().fill(DRColor.line).frame(height: 1)
                let expDate = batch.expiresAt
                let days = expDate.map { DRCalendar.dayDistance(from: today, to: $0) }
                let isUrgent = (days ?? Int.max) <= 14
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(batch.label)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            if idx == 0 && resolved.active.count > 1 {
                                Text("优先扣减")
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DRColor.tint, in: Capsule())
                            }
                        }
                        if let expDate {
                            let dateText = walletCivilDateDisplay(expDate, referenceYear: today.year)
                            let remainText: String = {
                                guard let d = days else { return "" }
                                return d == 0 ? " · 今天过期" : " · 剩 \(d) 天"
                            }()
                            Text(verbatim: "\(dateText) 过期\(remainText)")
                                .font(DRFont.caption)
                                .foregroundStyle(isUrgent ? DRColor.gold : DRColor.dim)
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: batch.quantity.formattedString)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(isUrgent ? DRColor.gold : DRColor.ink)
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(isUrgent ? DRColor.sand.opacity(0.28) : Color.clear)
            }

            ForEach(Array(resolved.pending.enumerated()), id: \.offset) { _, batch in
                Rectangle().fill(DRColor.line).frame(height: 1)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(batch.label)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("待到账")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DRColor.tint, in: Capsule())
                        }
                        let availText = batch.availableFrom.map { "预计 \(walletCivilDateDisplay($0, referenceYear: today.year)) 到账" } ?? "待到账"
                        let expText = batch.expiresAt.map { " · \(walletCivilDateDisplay($0, referenceYear: today.year)) 过期" } ?? ""
                        Text(verbatim: "\(availText)\(expText)")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: "+\(batch.quantity.formattedString)")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.accent)
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            ForEach(Array(resolved.expired.suffix(3).enumerated()), id: \.offset) { _, batch in
                Rectangle().fill(DRColor.line).frame(height: 1)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(batch.label) · 已过期")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        if let exp = batch.expiresAt {
                            Text(verbatim: "\(walletCivilDateDisplay(exp, referenceYear: today.year)) 失效")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: batch.quantity.formattedString)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .strikethrough()
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func performWalletWrite(_ write: () throws -> Void) {
        do {
            try write()
            store.scheduleNotificationReconcile()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private func walletStateLabel(_ st: EntitlementState) -> String {
    switch st {
    case .available: return "可用"
    case .claimable: return "待领取"
    case .promised: return "待发放"
    case .used: return "已使用"
    case .expired: return "已过期"
    case .fulfilled: return "已兑现"
    case .credited: return "已入账"
    }
}

private func walletDateDisplay(
    _ raw: String,
    referenceYear: Int = CalendarPlanner.civilDate(of: Date(), in: .current).year
) -> String {
    switch CalendarPlanner.parseDeadline(raw) {
    case .dateOnly(let day):
        let yearPrefix = day.year == referenceYear ? "" : "\(day.year)年"
        return "\(yearPrefix)\(day.month)月\(day.day)日"
    case .timed(let date):
        let c = DRCalendar.gregorian.dateComponents(in: .current, from: date)
        let year = c.year ?? referenceYear
        let yearPrefix = year == referenceYear ? "" : "\(year)年"
        return String(format: "%@%d月%d日 %02d:%02d", yearPrefix, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
    case nil:
        return raw
    }
}

private func shortLedgerDate(_ iso: String) -> String {
    guard iso.count >= 10 else { return iso }
    let parts = String(iso.prefix(10)).split(separator: "-")
    if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
        return "\(m)月\(d)日"
    }
    return String(iso.prefix(10))
}

private func walletCivilDateDisplay(_ date: CivilDate, referenceYear: Int? = nil) -> String {
    if let referenceYear, date.year == referenceYear {
        return "\(date.month)月\(date.day)日"
    }
    return "\(date.year)年\(date.month)月\(date.day)日"
}

private func walletPeriodDisplay(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.count == 4, trimmed.allSatisfy(\.isNumber) {
        return "\(trimmed) 年度"
    }
    let lowered = trimmed.lowercased()
    if lowered.hasSuffix("-annual") || lowered.hasSuffix("-yearly") || lowered.hasSuffix("-year") {
        let year = trimmed.prefix(4)
        if year.count == 4, year.allSatisfy(\.isNumber) {
            return "\(year) 年度"
        }
    }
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
    return trimmed
}

private func civilDayDistance(from start: CivilDate, to end: CivilDate) -> Int? {
    DRCalendar.dayDistance(from: start, to: end)
}

private func walletRemainingDays(_ raw: String, today: CivilDate) -> (text: String, isUrgent: Bool)? {
    guard let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
    let target: CivilDate = switch parsed {
    case .dateOnly(let d): d
    case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
    }
    guard let diff = civilDayDistance(from: today, to: target), diff >= 0 else {
        return nil
    }
    return (diff == 0 ? "今天到期" : "还剩 \(diff) 天", diff <= 7)
}

private struct WalletSharedHoldingRow: View {
    let holding: HoldingRecord
    let roleLabel: String
    let onTap: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        let row = HStack(spacing: 12) {
            IssuerMarkView(issuer: holding.institution, size: 22, cornerRadius: 6)
            Text("\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")")
                .font(DRFont.body)
                .foregroundStyle(DRColor.ink)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(roleLabel)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)
                .fixedSize()
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DRColor.dim)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(onTap != nil && isHovered ? DRColor.hover : .clear)
        .contentShape(Rectangle())

        if let onTap {
            Button(action: onTap) { row }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
        } else {
            row
        }
    }
}

func canMarkWalletVoucherUsed(_ entitlement: EntitlementRecord) -> Bool {
    entitlement.family == .voucherInstance && entitlement.state == .available && entitlement.rewardMetadata.pairing == nil
}

func canToggleWalletMute(_ entitlement: EntitlementRecord) -> Bool {
    [.available, .claimable, .promised].contains(entitlement.state)
        && (entitlement.expiresAt != nil || entitlement.expectedPayoutDeadline != nil || entitlement.family == .pointsMilesAccount)
}

func isDepletedAllowancePool(_ entitlement: EntitlementRecord, balance: ScaledQuantity?) -> Bool {
    entitlement.family == .allowancePool
        && !entitlement.usesRollingBatches
        && entitlement.state == .available
        && (balance.map { $0.minorUnits <= 0 } ?? false)
}

private func logKindTitle(_ entry: EntitlementLogEntry) -> String {
    if let rawBlock = entry.sourceBlock?.trimmingCharacters(in: .whitespacesAndNewlines),
       !rawBlock.isEmpty {
        switch (entry.kind, entry.origin) {
        case (.balanceCheckpoint, .official), (.grant, .official), (.use, .official):
            if rawBlock.contains("官方") || rawBlock.contains("短信") || rawBlock.contains("回执") {
                return rawBlock
            }
            return "官方短信 · \(rawBlock)"
        case (.use, .manualMac), (.calibration, .manualMac):
            if rawBlock.contains("手动") {
                return rawBlock
            }
            return "手动记录 · \(rawBlock)"
        default:
            return rawBlock
        }
    }
    switch (entry.kind, entry.origin) {
    case (.balanceCheckpoint, _): return "官方余额快照"
    case (.calibration, _): return "手动余额校准"
    case (.grant, _): return "权益发放 · 官方"
    case (.use, .official): return "官方核销回执"
    case (.use, .manualMac): return "手动记录"
    case (.use, .airlineAPI): return "航司同步扣减"
    }
}

private struct DRElevatedAccentCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DRFont.footnoteStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(
                isEnabled && isHovered ? DRColor.tint : DRColor.chipSurface,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        contrast == .increased ? DRColor.accent.opacity(0.55) : DRColor.line,
                        lineWidth: contrast == .increased ? 1 : 0.5
                    )
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

private struct RollingBatchGrantSheet: View {
    let store: WorkspaceStore
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = ""
    @State private var amountText: String = "3"
    @State private var grantDate: Date
    @State private var expiryDate: Date
    @State private var errorMessage: String?

    private var rule: RollingExpiryRule? {
        detail.entitlement.rewardMetadata.rollingExpiryRule
    }

    init(store: WorkspaceStore, detail: EntitlementDetailProjection) {
        self.store = store
        self.detail = detail
        let today = store.referenceDate
        let initialGrant = today.date(in: TimeZone.current.identifier, hour: 9, minute: 0) ?? Date()
        let initialExpiryCivil = detail.entitlement.rewardMetadata.rollingExpiryRule?.expiryDate(fromGrantDate: today)
            ?? today.addingDays(30)
        let initialExpiry = initialExpiryCivil.date(in: TimeZone.current.identifier, hour: 9, minute: 0) ?? initialGrant
        _grantDate = State(initialValue: initialGrant)
        _expiryDate = State(initialValue: initialExpiry)
        _label = State(initialValue: "\(today.month)月到账批次")
        let defaultAmount = detail.entitlement.rewardMetadata.rollingExpiryRule?.monthlyRedemptionCapMinorUnits
            .map { String(format: "%g", Double($0) / Double(ScaledQuantity.scaleFactor)) } ?? "3"
        _amountText = State(initialValue: defaultAmount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("录入滚动到期批次")
                .font(DRFont.detailTitle)
                .foregroundStyle(DRColor.ink)

            Text(detail.entitlement.title)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            Form {
                TextField("批次说明", text: $label, prompt: Text("如 1月到账 36+1 点数"))
                TextField("新增数量", text: $amountText, prompt: Text("例如 3"))
                DatePicker("到账日期", selection: $grantDate, displayedComponents: .date)
                    .onChange(of: grantDate) { _, newValue in
                        guard let rule else { return }
                        let grantCivil = CalendarPlanner.civilDate(of: newValue, in: .current)
                        let computed = rule.expiryDate(fromGrantDate: grantCivil)
                        if let computedDate = computed.date(in: TimeZone.current.identifier, hour: 9, minute: 0) {
                            expiryDate = computedDate
                        }
                    }
                DatePicker("到期日期", selection: $expiryDate, displayedComponents: .date)
            }
            .formStyle(.grouped)
            .frame(height: 195)

            if let rule {
                Text("已按规则自动推算到期日：\(rule.summaryText)")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存批次") {
                    guard let val = Double(amountText.trimmingCharacters(in: .whitespacesAndNewlines)), val > 0 else {
                        errorMessage = "请输入大于 0 的数量。"
                        return
                    }
                    let grantCivil = CalendarPlanner.civilDate(of: grantDate, in: .current)
                    let expiryCivil = CalendarPlanner.civilDate(of: expiryDate, in: .current)
                    guard expiryCivil >= grantCivil else {
                        errorMessage = "到期日期不能早于到账日期。"
                        return
                    }
                    do {
                        _ = try store.addRollingBatch(
                            entitlementId: detail.id,
                            amount: val,
                            availableFrom: grantCivil,
                            expiresAt: expiryCivil,
                            label: label
                        )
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
        .frame(width: 400)
    }
}

private func logDeltaDisplay(_ entry: EntitlementLogEntry) -> String {
    let scaled = ScaledQuantity(minorUnits: entry.deltaMinorUnits, unit: entry.unit)
    let quantity = entry.unit == .miles ? formattedGroupedQuantity(scaled) : scaled.formattedString
    return entry.kind == .grant ? "+\(quantity)" : quantity
}

// MARK: - Wallet Detail Sheets (Opaque Surfaces)

struct PoolDeductionSheet: View {
    let store: WorkspaceStore
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var amountText = "1"
    @State private var errorMessage: String?

    init(store: WorkspaceStore, detail: EntitlementDetailProjection) {
        self.store = store
        self.detail = detail
    }

    var body: some View {
        let amount = Double(amountText.trimmingCharacters(in: .whitespacesAndNewlines))
        let deduction = amount.flatMap { value in
            detail.remainingBalance.flatMap { balance -> ScaledQuantity? in
                guard value > 0, value <= NSDecimalNumber(decimal: balance.decimalValue).doubleValue else { return nil }
                return ScaledQuantity(double: value, unit: balance.unit)
            }
        }

        VStack(alignment: .leading, spacing: 14) {
            Text("记录使用")
                .font(DRFont.sheetTitle)

            if let balance = detail.remainingBalance {
                let presetMinorUnits: [Int64] = balance.unit == .count ? [100, 200, 300] : [50, 100, 200]
                HStack(spacing: 8) {
                    ForEach(presetMinorUnits, id: \.self) { minorUnits in
                        let preset = ScaledQuantity(minorUnits: minorUnits, unit: balance.unit)
                        Button(formattedGroupedQuantity(preset)) {
                            amountText = NSDecimalNumber(decimal: preset.decimalValue).stringValue
                        }
                        .buttonStyle(DRPillButtonStyle(deduction == preset ? .secondary : .neutral, compact: true))
                        .disabled(minorUnits > balance.minorUnits)
                    }
                    Spacer()
                }
            }

            HStack(spacing: 8) {
                Text("扣减数量")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                TextField("扣减数量", text: $amountText, prompt: Text("输入数量"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                if let unit = detail.remainingBalance?.unit {
                    Text(unitSuffix(unit))
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                }
            }

            if let deduction, let balance = detail.remainingBalance {
                let remaining = ScaledQuantity(minorUnits: balance.minorUnits - deduction.minorUnits, unit: balance.unit)
                Text("扣减后预计剩余：\(formattedGroupedQuantity(remaining))")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("确认扣减") {
                    guard let deduction, deduction.minorUnits > 0 else {
                        errorMessage = "请输入大于 0 且不超过余额的数量。"
                        return
                    }
                    do {
                        try store.deductSharedPool(entitlementId: detail.id, minorUnits: deduction.minorUnits)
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
        .frame(width: 390)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }

    private func unitSuffix(_ unit: MeasureUnit) -> String {
        switch unit {
        case .points: return "点"
        case .miles: return "里程"
        case .count: return "次"
        case .cny: return "元"
        case .usd: return "美元"
        case .hkd: return "港币"
        case .percent: return "%"
        }
    }
}

struct BalanceCalibrationSheet: View {
    let store: WorkspaceStore
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var balanceText: String
    @State private var errorMessage: String?

    init(store: WorkspaceStore, detail: EntitlementDetailProjection) {
        self.store = store
        self.detail = detail
        _balanceText = State(initialValue: detail.remainingBalance.map {
            NSDecimalNumber(decimal: $0.decimalValue).stringValue
        } ?? "")
    }

    private var unitLabel: String {
        if detail.entitlement.family == .pointsMilesAccount { return "里程" }
        switch detail.remainingBalance?.unit {
        case .points: return "点"
        case .miles: return "里程"
        case .count: return "次"
        case .cny: return "元"
        case .usd: return "美元"
        case .hkd: return "港币"
        case .percent: return "%"
        case nil: return "点"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(detail.entitlement.family == .pointsMilesAccount ? "校准里程" : "校准余额")
                .font(DRFont.sheetTitle)

            HStack(spacing: 8) {
                Text("当前剩余")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                TextField("当前剩余数量", text: $balanceText, prompt: Text("输入最新数值"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Text(unitLabel)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("保存校准") {
                    guard let val = Double(balanceText.trimmingCharacters(in: .whitespacesAndNewlines)),
                          val >= 0, val < Double(Int64.max) / Double(ScaledQuantity.scaleFactor) else {
                        errorMessage = "请输入有效的非负数值。"
                        return
                    }
                    do {
                        try store.calibrateBalance(entitlementId: detail.id, newBalance: val)
                        store.scheduleNotificationReconcile()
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
        .frame(width: 380)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }
}

struct PoolLedgerSheet: View {
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    init(detail: EntitlementDetailProjection) {
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("余额变动")
                .font(DRFont.sheetTitle)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(detail.activeLogs, id: \.id) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(logKindTitle(entry))
                                    .font(DRFont.bodyStrong)
                                Text(walletDateDisplay(entry.effectiveAt))
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Text(logDeltaDisplay(entry))
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(entry.kind == .grant ? DRColor.good : DRColor.ink)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 10)
                        Rectangle().fill(DRColor.line).frame(height: 1)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .clipped()
            .frame(maxHeight: 340)

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 420)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }
}

/// Voucher Credential Sheet matching `Credential.dc.html` (400pt wide, opaque surface, pure white QR safe zone in both Light & Dark).
struct VoucherCredentialSheet: View {
    let store: WorkspaceStore
    let entitlement: EntitlementRecord
    let code: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false
    @State private var confirmMarkUsed = false
    @State private var errorMessage: String?

    init(store: WorkspaceStore, entitlement: EntitlementRecord, code: String) {
        self.store = store
        self.entitlement = entitlement
        self.code = code
    }

    private var headerTitle: String {
        [entitlement.title, entitlement.valueDisplay]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var subtitleLine: String {
        let cardName = store.holdings.first(where: { entitlement.linkedHoldingIds.contains($0.id) })
            .map { "\($0.name)\($0.last4.map { " ··\($0)" } ?? "")" }
        let expText = entitlement.expiresAt.map { "\(walletDateDisplay($0)) 到期" }
        return [cardName, expText].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(DRFont.sheetTitle)
                    .foregroundStyle(DRColor.ink)
                if !subtitleLine.isEmpty {
                    Text(subtitleLine)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 200) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 200, height: 200)
                    .padding(20)
                    .background {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: colorScheme == .light ? Color.black.opacity(0.05) : .clear, radius: 3, y: 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                    }
            }

            Text(code)
                .font(DRFont.credentialCode)
                .tracking(1.5)
                .foregroundStyle(DRColor.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .textSelection(.enabled)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(spacing: 8) {
                Button {
                    copyTextToPasteboard(code)
                    copied = true
                } label: {
                    Label(copied ? "已复制券码" : "复制券码", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 38)
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)

                if entitlement.state == .available {
                    Button {
                        confirmMarkUsed = true
                    } label: {
                        Text("标记已用…")
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(.drNeutral)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drCompactNeutral)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 4)
        }
        .padding(.top, 22)
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
        .frame(width: 400)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
        .confirmationDialog("确认将此券标记为已使用？", isPresented: $confirmMarkUsed, titleVisibility: .visible) {
            Button("确认已使用", role: .destructive) {
                do {
                    try store.markVoucherUsed(entitlementId: entitlement.id)
                    store.scheduleNotificationReconcile()
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

struct ManualDeliverySheet: View {
    let store: WorkspaceStore
    let entitlement: EntitlementRecord
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var expiry = ""
    @State private var errorMessage: String?

    init(store: WorkspaceStore, entitlement: EntitlementRecord) {
        self.store = store
        self.entitlement = entitlement
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("确认权益到账")
                .font(DRFont.sheetTitle)
            Text(entitlement.title)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            VStack(alignment: .leading, spacing: 10) {
                TextField("券码", text: $code, prompt: Text("券码（选填）"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                TextField("有效期", text: $expiry, prompt: Text("有效期（选填，如 2026-12-31）"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            .padding(14)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }
            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("确认到账") {
                    do {
                        try store.recordManualDelivery(entitlementId: entitlement.id, credentialCode: code, expiresAt: expiry)
                        store.scheduleNotificationReconcile()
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
        .frame(width: 380)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }
}

/// Editable Card / Account Profile Sheet (opaque surface).
public struct HoldingProfileEditorSheet: View {
    let store: WorkspaceStore
    let holding: HoldingRecord
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var last4: String
    @State private var region: String
    @State private var annualFeeForm: CardAnnualFeeFormState
    @State private var billingCycleForm: CardBillingCycleFormState
    @State private var isPrimaryCard: Bool?
    @State private var showImpactAlert = false
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, holding: HoldingRecord) {
        self.store = store
        self.holding = holding
        _name = State(initialValue: holding.name)
        _last4 = State(initialValue: holding.last4 ?? "")
        _region = State(initialValue: holding.region ?? "")
        _annualFeeForm = State(initialValue: CardAnnualFeeFormState(from: holding.annualFee, referenceDate: store.referenceDate))
        _billingCycleForm = State(initialValue: CardBillingCycleFormState(from: holding.billingCycle))
        _isPrimaryCard = State(initialValue: holding.holdingMetadata.isPrimaryCard)
    }

    private var isCard: Bool { holding.kind == .card }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: holding.institution, size: 28, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isCard ? "卡片资料" : "账户资料")
                        .font(DRFont.sheetTitle)
                    Text(holding.institution)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
            }

            if isCard {
                ScrollView {
                    editorFormSections
                }
                .frame(maxHeight: 500)
            } else {
                editorFormSections
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("保存资料") {
                    let suffix = last4.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !suffix.isEmpty {
                        let digits = "0123456789"
                        if isCard {
                            guard suffix.count == 4, suffix.allSatisfy(digits.contains) else {
                                errorMessage = "卡号尾号须为 4 位数字。"
                                return
                            }
                        } else {
                            let alphanumeric = digits + "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
                            guard suffix.allSatisfy(alphanumeric.contains) else {
                                errorMessage = "账户号仅支持英文字母和数字。"
                                return
                            }
                        }
                    }
                    let feeUpdate: CardAnnualFee??
                    let billingUpdate: CardBillingCycle??
                    if isCard {
                        switch annualFeeForm.build(asOf: store.referenceDate) {
                        case .success(let builtFee):
                            feeUpdate = .some(builtFee)
                        case .failure(let error):
                            errorMessage = error.message
                            return
                        }
                        switch billingCycleForm.build() {
                        case .success(let builtCycle):
                            billingUpdate = .some(builtCycle)
                        case .failure(let error):
                            errorMessage = error.message
                            return
                        }
                    } else {
                        feeUpdate = .none
                        billingUpdate = .none
                    }
                    do {
                        try store.updateHolding(
                            id: holding.id,
                            name: name,
                            last4: suffix,
                            region: region,
                            annualFee: feeUpdate,
                            billingCycle: billingUpdate,
                            isPrimaryCard: isCard ? .some(isPrimaryCard) : nil,
                            basedOn: holding
                        )
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: isCard ? 450 : 420)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
        .alert(isCard ? "换卡或停用影响" : "停用或变更账户影响", isPresented: $showImpactAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(isCard
                 ? "修改尾号不会影响历史已记录流水；若停用此卡，共享权益池余额会在其余有效卡片下继续保留，独立券码不受影响。"
                 : "修改会员号或备注不会影响历史里程与变动流水；独立权益与历史记录将继续保留。")
        }
    }

    private var editorFormSections: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                profileRow("名称") {
                    TextField("名称", text: $name, prompt: Text("必填"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                profileRow(isCard ? "卡号尾号" : "会员号") {
                    TextField(
                        isCard ? "卡号后四位" : "会员号 / 尾号",
                        text: $last4,
                        prompt: Text(isCard ? "选填，4 位数字" : "选填，字母或数字")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                }
                if isCard {
                    profileRow("主附卡") {
                        Picker("主附卡", selection: $isPrimaryCard) {
                            Text("未确认").tag(nil as Bool?)
                            Text("主卡").tag(true as Bool?)
                            Text("附属卡").tag(false as Bool?)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                }
                profileRow("地区 / 备注") {
                    TextField("地区 / 备注", text: $region, prompt: Text("选填，如中国内地"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(14)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            if isCard {
                CardBillingCycleFormSection(
                    state: $billingCycleForm,
                    labelWidth: 76
                )
                .padding(14)
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }

                CardAnnualFeeFormSection(
                    state: $annualFeeForm,
                    referenceDate: store.referenceDate,
                    labelWidth: 76
                )
                .padding(14)
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }

            Button(isCard ? "查看换卡或停用影响 ›" : "查看停用或变更账户影响 ›") {
                showImpactAlert = true
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)
        }
    }

    private func profileRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: 76, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
