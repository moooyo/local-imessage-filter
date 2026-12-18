import DealRadarCore
import SwiftUI

/// Wallet status filter bar (`当前 / 待领取 / 待发放 / 已使用 / 已过期`) matching `Wallet.dc.html`.
public struct WalletHeaderControlsView: View {
    @Bindable var store: WorkspaceStore
    let onOpenManage: (() -> Void)?

    private static let primaryFilters: [WalletStatusFilter] = [
        .current, .claimable, .promised, .used, .expired
    ]

    public init(store: WorkspaceStore, onOpenManage: (() -> Void)? = nil) {
        self.store = store
        self.onOpenManage = onOpenManage
    }

    public var body: some View {
        let filters: [WalletStatusFilter] = Self.primaryFilters.contains(store.selectedWalletStatus)
            ? Self.primaryFilters
            : Self.primaryFilters + [store.selectedWalletStatus]

        if store.walletDisplayMode == .byCard {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(filters) { filter in
                        let on = store.selectedWalletStatus == filter
                        Button {
                            store.selectedWalletStatus = filter
                        } label: {
                            Text(filter.title)
                                .font(DRFont.footnote.weight(on ? .semibold : .regular))
                                .foregroundStyle(on ? Color.white : DRColor.ink)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(on ? DRColor.solid : DRColor.hover, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
        }
    }
}

/// Compact Wallet row matching `Wallet.dc.html` (`30×30 r:8` soft-blue symbol box, status pill, bold trailing value).
public struct WalletEntitlementRowView: View {
    let row: WalletEntitlementRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenAirlineMember: ((String) -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false
    @State private var confirmMarkUsed = false
    @State private var confirmDelete = false
    @State private var showCredentialSheet = false

    public init(
        row: WalletEntitlementRow,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenAirlineMember: ((String) -> Void)? = nil
    ) {
        self.row = row
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenAirlineMember = onOpenAirlineMember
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

                HStack(spacing: 6) {
                    if row.entitlement.family == .pointsMilesAccount && row.entitlement.airlineMetadata.sessionNeedsReauth {
                        SemanticTag("需重新登录", tone: .warning)
                    } else if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
                        SemanticTag("共享", tone: .accent)
                    } else {
                        EntitlementStateBadge(state: row.entitlement.state)
                    }

                    if let desc = subtitleLine {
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
                Text(compactValue)
                    .font(DRFont.rowTitle.weight(.bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
        .onTapGesture { onSelect?() }
        .onHover { isHovered = $0 }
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
            return formattedGroupedQuantity(balance)
        }
        return row.displayValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var compactTrailingValue: String? {
        let value = formattedRowValue
        guard !value.isEmpty, value.count <= 14 else { return nil }
        return value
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
            case .voucherInstance: return "ticket"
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
            .background(isSelected ? DRColor.paper : DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var subtitleLine: String? {
        if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
            return "\(row.sharedCardCount) 张卡共享"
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

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    public init(
        row: WalletExpiryRow,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenAirlineMember: ((AirlineEventIdentity) -> Void)? = nil
    ) {
        self.row = row
        self.store = store
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenAirlineMember = onOpenAirlineMember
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

            if !expiryAmount.isEmpty && expiryAmount.count <= 16 {
                Text(expiryAmount)
                    .font(DRFont.rowTitle.weight(.bold))
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
        .onTapGesture { onSelect?() }
        .onHover { isHovered = $0 }
        .contextMenu {
            if let store {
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

    private var expiryTitle: String {
        if case .airlineValidity(let event) = row.source {
            return event.kind == .redeemableExpiry ? "可兑换里程到期" : "定级里程与航段 · 本期考核截止"
        }
        return row.title
    }

    private var expirySubtitle: String {
        if case .airlineValidity(let event) = row.source {
            return event.kind == .redeemableExpiry
                ? "\(event.accountTitle) · 官方批次"
                : "\(event.accountTitle) · 合并为 1 项"
        }
        let cardLabel: String = {
            if let card = store?.entitlementDetail(entitlementId: row.entitlementID, contextHoldingId: nil)?.linkedHoldings.first {
                return "\(card.name)\(card.last4.map { " ··\($0)" } ?? "")"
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
        guard case .airlineValidity(let event) = row.source else { return row.detail }
        if let miles = event.redeemableMiles { return formattedGroupedQuantity(miles) }
        let parts = [
            event.qualifyingMilesRolloff.map { formattedGroupedQuantity($0) },
            event.qualifyingSegmentsRolloff.map { formattedSegments($0) }
        ].compactMap { $0 }
        return parts.isEmpty ? "考核截止" : parts.joined(separator: " · ")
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
    let ui: PreviewUIActions?
    @Environment(\.isCompactDetail) private var isCompact

    @State private var showDeductionSheet = false
    @State private var showCalibrationSheet = false
    @State private var showLedgerSheet = false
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
        ui: PreviewUIActions? = nil
    ) {
        self.store = store
        self.entitlementId = entitlementId
        self.contextHoldingId = contextHoldingId
        self.onEditHolding = onEditHolding
        self.onOpenAirlineMember = onOpenAirlineMember
        self.ui = ui
    }

    public var body: some View {
        Group {
            if let detail = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: contextHoldingId) {
                let isStaleAirline = detail.entitlement.family == .pointsMilesAccount
                    && detail.entitlement.airlineMetadata.sessionNeedsReauth

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        detailHeader(detail, isStaleAirline: isStaleAirline)

                        heroValueBlock(detail, isStaleAirline: isStaleAirline)

                        if detail.entitlement.family == .allowancePool {
                            sharedPoolBody(detail)
                        } else if detail.entitlement.family == .voucherInstance {
                            voucherBody(detail)
                        } else if detail.entitlement.family == .pointsMilesAccount {
                            airlineBody(detail)
                        } else {
                            genericEntitlementBody(detail)
                        }

                        if canToggleWalletMute(detail.entitlement) {
                            expiryReminderRow(detail.entitlement)
                        }
                    }
                    .padding(.horizontal, isCompact ? 16 : 36)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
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
                .sheet(isPresented: $showLedgerSheet) {
                    PoolLedgerSheet(detail: detail)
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
                .confirmationDialog("移入回收站？", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("移入回收站", role: .destructive) {
                        performWalletWrite { _ = try store.softDeleteEntitlement(id: detail.id) }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("\(detail.entitlement.title) · 将保留 30 天，可在回收站恢复。")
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

    // MARK: - Header & Hero

    @ViewBuilder
    private func detailHeader(_ detail: EntitlementDetailProjection, isStaleAirline: Bool) -> some View {
        let ent = detail.entitlement
        if ent.family == .allowancePool {
            let periodSubtitle = ent.expiresAt.map { "有效至 \(walletDateDisplay($0))" } ?? "无到期日"
            RecordIdentityHeaderView(
                issuer: "共享权益池 · \(IssuerRegistry.canonicalName(for: ent.issuer))",
                subtitle: periodSubtitle,
                onTapIssuer: {
                    store.openInstitution(IssuerRegistry.canonicalKey(for: ent.issuer))
                },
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

        return VStack(alignment: .leading, spacing: 4) {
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
                    } else {
                        EntitlementStateBadge(state: ent.state)
                    }
                }
                .padding(.leading, 4)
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
    private func sharedPoolBody(_ detail: EntitlementDetailProjection) -> some View {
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
                    let row = HStack(spacing: 12) {
                        IssuerMarkView(issuer: holding.institution, size: 22, cornerRadius: 6)
                        Text("\(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")")
                            .font(DRFont.body)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                        Spacer()
                        Text(idx == 0 ? "主卡" : "共享")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DRColor.dim)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())

                    if let onEditHolding {
                        Button { onEditHolding(holding) } label: { row }
                            .buttonStyle(.plain)
                    } else {
                        row
                    }
                }
            }
            .drElevatedCard(cornerRadius: 14)
        }

        // Inline Balance Ledger Table (Handoff §5.5 & Wallet.dc.html)
        if !detail.activeLogs.isEmpty {
            let ledgerRows = computeLedgerRows(detail.activeLogs)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("余额变动")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Button(showLedgerInline ? "收起" : "展开") {
                        showLedgerInline.toggle()
                    }
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }

                if showLedgerInline {
                    VStack(spacing: 0) {
                        // Header row
                        HStack(spacing: 8) {
                            Text("日期")
                                .frame(width: 78, alignment: .leading)
                            Text("变动")
                                .frame(width: 56, alignment: .trailing)
                            Text("余额")
                                .frame(width: 56, alignment: .trailing)
                            Text("依据")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                        }
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)

                        ForEach(Array(ledgerRows.enumerated()), id: \.element.id) { _, item in
                            Rectangle().fill(DRColor.line).frame(height: 1)
                            HStack(spacing: 8) {
                                Text(shortLedgerDate(item.entry.effectiveAt))
                                    .foregroundStyle(DRColor.ink)
                                    .monospacedDigit()
                                    .frame(width: 78, alignment: .leading)
                                Text(item.deltaText)
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(item.isPositive ? DRColor.good : DRColor.ink)
                                    .monospacedDigit()
                                    .frame(width: 56, alignment: .trailing)
                                Text(item.runningBalanceText)
                                    .foregroundStyle(DRColor.ink)
                                    .monospacedDigit()
                                    .frame(width: 56, alignment: .trailing)
                                Text(logKindTitle(item.entry))
                                    .foregroundStyle(DRColor.dim)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 8)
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

    // MARK: - Single Voucher Body (WalletExpiry.dc.html)

    @ViewBuilder
    private func voucherBody(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        let expiryRaw = ent.state == .promised ? ent.expectedPayoutDeadline : ent.expiresAt
        let expiryFormatted = expiryRaw.map { walletDateDisplay($0) } ?? "无到期日"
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
                            Text("· \(remaining)")
                                .foregroundStyle(DRColor.gold)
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
                    Text("可用时间")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text("\(shortLedgerDate(ent.createdAt)) 起")
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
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
                    Text("归属")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(detail.linkedHoldings.first.map { "\($0.name)\($0.last4.map { " ··\($0)" } ?? "")" } ?? "独立权益")
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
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
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("券码")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    Text(revealVoucherCode ? code : maskVoucherCode(code))
                        .font(DRFont.code)
                        .tracking(1.0)
                        .foregroundStyle(DRColor.ink)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 4)

                Button(revealVoucherCode ? "隐藏" : "显示") {
                    revealVoucherCode.toggle()
                }
                .buttonStyle(.drCompactNeutral)

                Button {
                    copyTextToPasteboard(code)
                    store.showToast("已复制券码")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text("复制券码")
                    }
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(DRColor.paper, in: Capsule())
                    .overlay { Capsule().strokeBorder(DRColor.line, lineWidth: 0.5) }
                }
                .buttonStyle(.plain)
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
        if meta.sessionNeedsReauth {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DRColor.gold)
                Text("官方登录已失效 · 当前为历史快照")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.gold)
                Spacer(minLength: 6)
                if let onOpenAirlineMember {
                    Button("查看账户") { onOpenAirlineMember(detail.id) }
                        .buttonStyle(.drCompactNeutral)
                }
            }
            .padding(14)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            let events = store.airlineAccounts(forInstitutionKey: IssuerRegistry.canonicalKey(for: detail.entitlement.issuer))
                .first(where: { $0.id == detail.id })?.validityEvents ?? []
            if !events.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("到期与考核日程")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    VStack(spacing: 0) {
                        ForEach(Array(events.enumerated()), id: \.element.identity.stableID) { idx, ev in
                            HStack(spacing: 12) {
                                Text(ev.localDate.isoString)
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.ink)
                                    .monospacedDigit()
                                    .frame(width: 88, alignment: .leading)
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
                    }
                    .drElevatedCard(cornerRadius: 14)
                }
            }
        }

        VStack(spacing: 0) {
            EditorialKVRow("会员等级", value: meta.eliteTier ?? "未记录")
            if let tierExpiry = meta.tierExpiresAt {
                EditorialKVRow("等级有效期", value: tierExpiry.isoString)
            }
            EditorialKVRow("定级里程", value: meta.qualifyingMiles.map(formattedGroupedQuantity) ?? "未刷新")
            EditorialKVRow("定级航段", value: meta.qualifyingSegments.map(formattedSegments) ?? "未刷新", showBottomDivider: meta.lastRefreshedAt != nil)
            if let refreshed = meta.lastRefreshedAt {
                EditorialKVRow(meta.sessionNeedsReauth ? "上次确认" : "官方刷新", value: walletDateDisplay(refreshed), showBottomDivider: false)
            }
        }
        .padding(.horizontal, 16)
        .drElevatedCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func genericEntitlementBody(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        VStack(spacing: 0) {
            EditorialKVRow("当前状态", value: walletStateLabel(ent.state))
            if ent.state == .promised, let payout = ent.expectedPayoutDeadline {
                EditorialKVRow("最晚发放", value: walletDateDisplay(payout))
            } else if let exp = ent.expiresAt {
                EditorialKVRow(ent.state == .claimable ? "领取期限" : "到期日", value: walletDateDisplay(exp))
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

    private func expiryReminderRow(_ ent: EntitlementRecord) -> some View {
        HStack(spacing: 12) {
            Text("到期提醒 · 提前 7 天、1 天")
                .font(DRFont.body)
                .foregroundStyle(DRColor.ink)
            Spacer()
            Toggle("", isOn: Binding(
                get: { !ent.muted },
                set: { _ in performWalletWrite { try store.toggleEntitlementMute(id: ent.id) } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("到期提醒")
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
        if event.kind == .redeemableExpiry { return "可兑换里程到期" }
        return event.hasEvaluationCutoff ? "本期考核截止" : "定级有效期变动"
    }

    private func airlineEventSubtitle(_ event: AirlineValidityEvent) -> String? {
        if event.kind == .redeemableExpiry {
            return event.redeemableMiles.map { "\(formattedGroupedQuantity($0))到期" }
        }
        let parts = [
            event.qualifyingMilesRolloff.map { "定级里程 \(formattedGroupedQuantity($0))" },
            event.qualifyingSegmentsRolloff.map { "定级航段 \(formattedSegments($0))" }
        ].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "、") + "不再计入"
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

private func walletDateDisplay(_ raw: String) -> String {
    switch CalendarPlanner.parseDeadline(raw) {
    case .dateOnly(let day): return "\(day.month)月\(day.day)日"
    case .timed(let date):
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents(in: .current, from: date)
        return String(format: "%d月%d日 %02d:%02d", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
    case nil: return raw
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

private func walletRemainingDays(_ raw: String, today: CivilDate) -> String? {
    guard let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
    let target: CivilDate = switch parsed {
    case .dateOnly(let d): d
    case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
    }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .gmt
    guard let s = cal.date(from: DateComponents(year: today.year, month: today.month, day: today.day)),
          let e = cal.date(from: DateComponents(year: target.year, month: target.month, day: target.day)),
          let diff = cal.dateComponents([.day], from: s, to: e).day, diff >= 0 else {
        return nil
    }
    return diff == 0 ? "今天到期" : "还剩 \(diff) 天"
}

func canMarkWalletVoucherUsed(_ entitlement: EntitlementRecord) -> Bool {
    entitlement.family == .voucherInstance && entitlement.state == .available && entitlement.rewardMetadata.pairing == nil
}

func canToggleWalletMute(_ entitlement: EntitlementRecord) -> Bool {
    [.available, .claimable, .promised].contains(entitlement.state)
        && (entitlement.expiresAt != nil || entitlement.expectedPayoutDeadline != nil || entitlement.family == .pointsMilesAccount)
}

private func logKindTitle(_ entry: EntitlementLogEntry) -> String {
    switch (entry.kind, entry.origin) {
    case (.balanceCheckpoint, _): return "官方余额快照"
    case (.calibration, _): return "手动余额校准"
    case (.grant, _): return "权益发放 · 官方"
    case (.use, .official): return "官方核销回执"
    case (.use, .manualMac): return "手动记录"
    case (.use, .airlineAPI): return "航司同步扣减"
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
                HStack(spacing: 8) {
                    ForEach([50, 100, 200] as [Int64], id: \.self) { minorUnits in
                        let preset = ScaledQuantity(minorUnits: minorUnits, unit: balance.unit)
                        Button(preset.formattedString) {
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
                Text("扣减后预计剩余：\(remaining.formattedString)")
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
        .drOpaqueSheetSurface()
        .frame(width: 390)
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
        .drOpaqueSheetSurface()
        .frame(width: 380)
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
                VStack(spacing: 0) {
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
            .frame(maxHeight: 340)

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
        .frame(width: 420)
    }
}

/// Voucher Credential Sheet matching `Credential.dc.html` (400pt wide, opaque surface, pure white QR safe zone in both Light & Dark).
struct VoucherCredentialSheet: View {
    let store: WorkspaceStore
    let entitlement: EntitlementRecord
    let code: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var confirmMarkUsed = false
    @State private var errorMessage: String?

    init(store: WorkspaceStore, entitlement: EntitlementRecord, code: String) {
        self.store = store
        self.entitlement = entitlement
        self.code = code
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
                Text("\(entitlement.title) · \(entitlement.valueDisplay)")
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

            if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 208) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 208, height: 208)
                    .padding(18)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                    }
            }

            Text(code)
                .font(DRFont.credentialCode)
                .tracking(1.5)
                .foregroundStyle(DRColor.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(spacing: 8) {
                Button {
                    copyTextToPasteboard(code)
                    copied = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "已复制券码" : "复制券码")
                    }
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(DRColor.solid, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)

                if entitlement.state == .available {
                    Button {
                        confirmMarkUsed = true
                    } label: {
                        Text("标记已用…")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(DRColor.hover, in: Capsule())
                    }
                    .buttonStyle(.plain)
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
        .drOpaqueSheetSurface()
        .frame(width: 400)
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
        .drOpaqueSheetSurface()
        .frame(width: 380)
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
    @State private var showImpactAlert = false
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, holding: HoldingRecord) {
        self.store = store
        self.holding = holding
        _name = State(initialValue: holding.name)
        _last4 = State(initialValue: holding.last4 ?? "")
        _region = State(initialValue: holding.region ?? "")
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
                profileRow("地区 / 备注") {
                    TextField("地区 / 备注", text: $region, prompt: Text("选填，如中国内地"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(14)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button(isCard ? "查看换卡或停用影响 ›" : "查看停用或变更账户影响 ›") {
                showImpactAlert = true
            }
            .font(DRFont.footnoteStrong)
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)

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
                    do {
                        try store.updateHolding(id: holding.id, name: name, last4: suffix, region: region)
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
        .drOpaqueSheetSurface()
        .frame(width: 420)
        .alert(isCard ? "换卡或停用影响" : "停用或变更账户影响", isPresented: $showImpactAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(isCard
                 ? "修改尾号不会影响历史已记录流水；若停用此卡，共享权益池余额会在其余有效卡片下继续保留，独立券码不受影响。"
                 : "修改会员号或备注不会影响历史里程与变动流水；独立权益与历史记录将继续保留。")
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
