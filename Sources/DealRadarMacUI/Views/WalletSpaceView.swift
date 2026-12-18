import DealRadarCore
import SwiftUI

/// Unified Wallet mode switcher (`按卡片 / 账户 | 按到期`) + `管理` button + single-row borderless 8-state status pills.
public struct WalletHeaderControlsView: View {
    @Bindable var store: WorkspaceStore
    let onOpenManage: (() -> Void)?

    public init(store: WorkspaceStore, onOpenManage: (() -> Void)? = nil) {
        self.store = store
        self.onOpenManage = onOpenManage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DRSegmentedControl(selection: $store.walletDisplayMode, options: WalletDisplayMode.allCases, title: \.title)
                    .accessibilityLabel("卡包视图")

                Spacer()

                if let onOpenManage {
                    Button("管理", action: onOpenManage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                        .buttonStyle(.plain)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(WalletStatusFilter.allCases) { filter in
                        let on = store.selectedWalletStatus == filter
                        Button {
                            store.selectedWalletStatus = filter
                        } label: {
                            Text(filter.title)
                                .font(.system(size: 12, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? DRColor.accent : DRColor.dim)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(on ? DRColor.tint : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

/// Compact Wallet row with 32pt soft-blue symbol box matching `walletRow()` in `docs/design/views.js`.
public struct WalletEntitlementRowView: View {
    let row: WalletEntitlementRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenAirlineMember: ((String) -> Void)?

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

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.entitlement.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if row.entitlement.muted {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer(minLength: 4)
                    Text(row.displayValue)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                }

                if let desc = subtitleLine {
                    Text(desc)
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                        .monospacedDigit()
                }

                HStack(spacing: 6) {
                    EntitlementStateBadge(state: row.entitlement.state)
                    if let expiry = row.expiryDisplay {
                        Text(expiry)
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isSelected ? DRColor.accent.opacity(0.24) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect?() }
        .onHover { isHovered = $0 }
        .contextMenu {
            if let store {
                let entitlement = row.entitlement
                if canMarkWalletVoucherUsed(entitlement) {
                    if entitlement.credentialCode != nil {
                        Button { showCredentialSheet = true } label: { Label("查看券码", systemImage: "ticket") }
                    }
                    Button { confirmMarkUsed = true } label: { Label("标记已用…", systemImage: "checkmark.circle") }
                }

                if canToggleWalletMute(entitlement) {
                    Button {
                        performWalletRowWrite(store) { try store.toggleEntitlementMute(id: entitlement.id) }
                    } label: {
                        Label(entitlement.muted ? "恢复此项提醒" : "静音此项提醒", systemImage: entitlement.muted ? "bell" : "bell.slash")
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
                            Label("打开会员账户速览", systemImage: "person.crop.circle")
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
            case .allowancePool: return "square.stack.3d.up"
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
            .frame(width: 32, height: 32)
            .background(isSelected ? DRColor.paper : DRColor.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var subtitleLine: String? {
        var parts: [String] = []
        if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
            parts.append("\(row.sharedCardCount) 张卡共享")
        }
        if let latest = row.latestChangeText, !latest.isEmpty {
            parts.append(latest)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Strictly dated row for Wallet `按到期` view (with selection highlight & context menu).
public struct WalletExpiryRowView: View {
    let row: WalletExpiryRow
    let store: WorkspaceStore?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    let onOpenAirlineMember: ((AirlineEventIdentity) -> Void)?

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
        HStack(spacing: 11) {
            IssuerMarkView(issuer: row.issuer, size: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(expiryTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(expiryAmount)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if case .airlineValidity(let event) = row.source {
                    Text(event.kind == .redeemableExpiry ? "可兑换里程批次" : row.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if case .airlineValidity(let air) = row.source {
                        SemanticTag(air.kind == .redeemableExpiry ? "兑换到期" : "定级考核", tone: .warning)
                    } else if let st = row.state {
                        EntitlementStateBadge(state: st)
                    }
                    Text(row.localDate.isoString)
                        .font(.system(size: 11.5))
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                    if row.isMuted {
                        Text("· 已静音")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isSelected ? DRColor.accent.opacity(0.24) : .clear, lineWidth: 1)
        )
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
                        Label(row.isMuted ? "恢复到期提醒" : "静音此权益提醒", systemImage: row.isMuted ? "bell" : "bell.slash")
                    }
                }
            }
        }
    }

    private var expiryTitle: String {
        if case .airlineValidity(let event) = row.source { return event.accountTitle }
        return row.title
    }

    private var expiryAmount: String {
        guard case .airlineValidity(let event) = row.source else { return row.detail }
        if let miles = event.redeemableMiles { return "\(miles.formattedString)到期" }
        let count = [event.qualifyingMilesRolloff, event.qualifyingSegmentsRolloff].compactMap { $0 }.count
        return count == 0 ? "本期考核截止" : "定级变化 \(count) 项"
    }
}

/// Editorial Wallet Detail view matching `benefitDetail()` in `docs/design/views.js` + `airlineDetail()` in `airline.js`.
public struct WalletDetailView: View {
    let store: WorkspaceStore
    let entitlementId: String
    let contextHoldingId: String?
    let onEditHolding: ((HoldingRecord) -> Void)?
    let onOpenAirlineMember: ((String) -> Void)?
    @Environment(\.isCompactDetail) private var isCompact

    @State private var showDeductionSheet = false
    @State private var showCalibrationSheet = false
    @State private var showLedgerSheet = false
    @State private var showCredentialSheet = false
    @State private var showDeliverySheet = false
    @State private var confirmClaim = false
    @State private var confirmMarkUsed = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    public init(
        store: WorkspaceStore,
        entitlementId: String,
        contextHoldingId: String?,
        onEditHolding: ((HoldingRecord) -> Void)? = nil,
        onOpenAirlineMember: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.entitlementId = entitlementId
        self.contextHoldingId = contextHoldingId
        self.onEditHolding = onEditHolding
        self.onOpenAirlineMember = onOpenAirlineMember
    }

    public var body: some View {
        Group {
            if let detail = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: contextHoldingId) {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            RecordIdentityHeaderView(
                                issuer: detail.entitlement.issuer,
                                subtitle: walletFamilyDisplay(detail.entitlement.family),
                                onTapIssuer: {
                                    store.openInstitution(IssuerRegistry.canonicalKey(for: detail.entitlement.issuer))
                                }
                            ) {
                                HStack(spacing: 8) {
                                    EntitlementStateBadge(state: detail.entitlement.state)
                                    walletItemMenu(detail.entitlement)
                                }
                            }

                            Text(detail.entitlement.title)
                                .font(.system(size: 25, weight: .bold))
                                .tracking(-0.5)
                                .foregroundStyle(DRColor.ink)
                                .padding(.top, 18)

                            // Prominent balance hero for pools & airline miles
                            if detail.entitlement.family == .allowancePool || detail.entitlement.family == .pointsMilesAccount {
                                let balanceLayout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                                balanceLayout {
                                    Text(detail.remainingBalance?.formattedString ?? detail.entitlement.valueDisplay)
                                        .accessibilityIdentifier("wallet.detail.balance")
                                        .font(.system(size: 31, weight: .bold))
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                    if detail.entitlement.family == .allowancePool && detail.linkedHoldings.count > 1 {
                                        SemanticTag("\(detail.linkedHoldings.count) 张卡共享", tone: .accent)
                                    }
                                }
                                .padding(.top, 8)
                            } else {
                                Text(detail.entitlement.valueDisplay)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                                    .padding(.top, 6)
                            }

                            if detail.entitlement.family == .allowancePool, detail.remainingBalance?.minorUnits == 0 {
                                Label("余额已用完，可随时校准或查看流水。", systemImage: "info.circle")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(DRColor.dim)
                                    .padding(.top, 12)
                            }

                            // Airline stale-login warning + verified timeline
                            if detail.entitlement.family == .pointsMilesAccount {
                                airlineDetailSection(detail)
                                    .padding(.top, 14)
                            }

                            // Flat KV rows
                            VStack(spacing: 0) {
                                if detail.entitlement.family == .pointsMilesAccount {
                                    airlineMetadataRows(detail.entitlement.airlineMetadata)
                                } else {
                                    if detail.entitlement.state == .claimable || detail.entitlement.state == .promised {
                                        EditorialKVRow("当前状态", value: stateDisplayText(detail.entitlement.state))
                                    }
                                    if detail.entitlement.state == .promised, let payout = detail.entitlement.expectedPayoutDeadline {
                                        EditorialKVRow("最晚发放", value: walletDateDisplay(payout))
                                    } else if let exp = detail.entitlement.expiresAt {
                                        EditorialKVRow(detail.entitlement.state == .claimable ? "领取期限" : "到期日", value: walletDateDisplay(exp))
                                    }
                                    if let code = detail.entitlement.credentialCode, !code.isEmpty {
                                        EditorialKVRow("凭证尾号", value: String(code.suffix(4)))
                                    }
                                    if let offerTitle = detail.linkedOfferTitle {
                                        EditorialKVRow("所属活动", value: offerTitle)
                                    }
                                }
                                if detail.linkedHoldings.isEmpty, detail.entitlement.family != .pointsMilesAccount {
                                    EditorialKVRow("归属", value: "独立权益 · 未关联卡片")
                                }
                            }
                            .padding(.top, 14)

                            if let offerId = detail.entitlement.linkedOfferId, store.trackedCampaign(offerId: offerId) != nil {
                                Button("查看跟踪") { store.openTrackedOffer(id: offerId, fromTitle: "卡包") }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(DRColor.accent)
                                    .padding(.top, 8)
                            }

                            if detail.entitlement.family == .voucherInstance,
                               let pairing = detail.entitlement.rewardMetadata.pairing {
                                EditorialSectionHeading("核对券码")
                                    .padding(.top, 12)
                                Text(detail.entitlement.state == .used ? "请选择已使用的券码。" : "请选择属于这张券的券码。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(DRColor.dim)
                                Menu("确认本券对应的码") {
                                    ForEach(pairing.codes, id: \.self) { code in
                                        Button(code) {
                                            performWalletWrite { try store.pairVoucherCode(code, basedOn: detail.entitlement) }
                                        }
                                    }
                                }
                            }

                            if detail.entitlement.family == .allowancePool {
                                linkedHoldingsSection(detail)
                            }
                            if let latest = detail.activeLogs.first {
                                latestLedgerSection(latest)
                            }
                            if detail.entitlement.family != .allowancePool {
                                linkedHoldingsSection(detail)
                            }

                            // Bottom mute toggle link (only when reminder is schedulable)
                            if canToggleWalletMute(detail.entitlement) {
                                Button {
                                    performWalletWrite { try store.toggleEntitlementMute(id: detail.id) }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: detail.entitlement.muted ? "bell.slash" : "bell")
                                            .font(.system(size: 12.5))
                                        Text(detail.entitlement.muted ? "到期提醒已静音 · 点击恢复" : "静音此权益到期提醒")
                                            .font(.system(size: 12.5, weight: .medium))
                                    }
                                    .foregroundStyle(DRColor.dim)
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 20)
                            }
                        }
                        .padding(.horizontal, isCompact ? 16 : 30)
                        .padding(.top, 24)
                        .padding(.bottom, 32)
                    }

                    // Fixed bottom ActionDockBar
                    walletBottomDock(detail)
                }
                .background(DRColor.paper)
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
                .confirmationDialog("确认标记为已使用？", isPresented: $confirmMarkUsed, titleVisibility: .visible) {
                    Button("确认已使用", role: .destructive) {
                        performWalletWrite { _ = try store.markVoucherUsed(entitlementId: detail.id) }
                    }
                    Button("取消", role: .cancel) {}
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

    @ViewBuilder
    private func walletItemMenu(_ entitlement: EntitlementRecord) -> some View {
        if entitlement.family != .pointsMilesAccount || canToggleWalletMute(entitlement) || onOpenAirlineMember != nil {
            Menu {
                if canMarkWalletVoucherUsed(entitlement) {
                    if entitlement.credentialCode != nil {
                        Button("查看券码") { showCredentialSheet = true }
                    }
                    Button("标记已用…") { confirmMarkUsed = true }
                }
                if canToggleWalletMute(entitlement) {
                    Button(entitlement.muted ? "恢复此项提醒" : "静音此项提醒") {
                        performWalletWrite { try store.toggleEntitlementMute(id: entitlement.id) }
                    }
                }
                if canMarkWalletVoucherUsed(entitlement) || canToggleWalletMute(entitlement) {
                    if entitlement.family != .pointsMilesAccount || onOpenAirlineMember != nil { Divider() }
                }
                if entitlement.family == .pointsMilesAccount {
                    if let onOpenAirlineMember {
                        Button("打开会员账户速览") { onOpenAirlineMember(entitlement.id) }
                    }
                } else {
                    Button("移入回收站…", role: .destructive) { confirmDelete = true }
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
            .accessibilityLabel("权益操作")
        }
    }

    private func latestLedgerSection(_ latest: EntitlementLogEntry) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("最近变动")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DRColor.dim)
                Spacer()
                Button { showLedgerSheet = true } label: {
                    HStack(spacing: 4) {
                        Text("全部流水")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DRColor.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 6)
            HStack {
                Text(logKindTitle(latest))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(DRColor.ink)
                Text(walletDateDisplay(latest.effectiveAt))
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                Spacer()
                Text(logDeltaDisplay(latest))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(latest.kind == .use ? DRColor.gold : DRColor.ink)
                    .monospacedDigit()
            }
        }
        .padding(.top, 14)
    }

    @ViewBuilder
    private func linkedHoldingsSection(_ detail: EntitlementDetailProjection) -> some View {
        let isAirline = detail.entitlement.family == .pointsMilesAccount
        let airlineAction = isAirline ? onOpenAirlineMember : nil
        if !detail.linkedHoldings.isEmpty || airlineAction != nil {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(isAirline ? "归属与账户" : detail.entitlement.family == .allowancePool ? "关联卡片" : "归属")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                    Spacer()
                    if let airlineAction {
                        Button { airlineAction(detail.id) } label: {
                            HStack(spacing: 4) {
                                Text("账户速览")
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DRColor.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 6)
                ForEach(detail.linkedHoldings, id: \.id) { holding in
                    if let onEditHolding {
                        Button { onEditHolding(holding) } label: {
                            linkedHoldingRow(holding, isInteractive: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        linkedHoldingRow(holding, isInteractive: false)
                    }
                }
            }
            .padding(.top, 14)
        }
    }

    private func linkedHoldingRow(_ holding: HoldingRecord, isInteractive: Bool) -> some View {
        HStack(spacing: 10) {
            IssuerMarkView(issuer: holding.institution, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(holding.name)\(holding.last4.map { " · \($0)" } ?? "")")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(DRColor.ink)
                Text(holding.institution)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DRColor.dim)
            }
            Spacer()
            if isInteractive {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(DRColor.line).frame(height: 1) }
    }

    @ViewBuilder
    private func airlineMetadataRows(_ meta: AirlineMetadata) -> some View {
        EditorialKVRow("会员等级", value: meta.eliteTier ?? "未记录")
        if let tierExpiry = meta.tierExpiresAt {
            EditorialKVRow("等级有效期", value: tierExpiry.isoString)
        }
        EditorialKVRow("定级里程", value: meta.qualifyingMiles?.formattedString ?? "未刷新")
        EditorialKVRow("定级航段", value: meta.qualifyingSegments.map { "\($0.decimalValue.formatted()) 航段" } ?? "未刷新")
        if let calibration = meta.calibratedAt {
            EditorialKVRow("手动校准", value: walletDateDisplay(calibration))
        }
        if let refreshed = meta.lastRefreshedAt {
            EditorialKVRow(meta.sessionNeedsReauth ? "上次确认" : "官方刷新", value: walletDateDisplay(refreshed))
        }
    }

    @ViewBuilder
    private func airlineDetailSection(_ detail: EntitlementDetailProjection) -> some View {
        let meta = detail.entitlement.airlineMetadata
        if meta.sessionNeedsReauth {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DRColor.gold)
                Text("官方登录已失效 · 当前为历史快照，到期日程已暂停核对。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.gold)
                Spacer()
            }
            .padding(12)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            if meta.redeemableBatchesPendingVerification {
                Text("可兑换里程已更新，兑换批次待官方核实。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
            }
            let events = store.airlineAccounts(forInstitutionKey: IssuerRegistry.canonicalKey(for: detail.entitlement.issuer))
                .first(where: { $0.id == detail.id })?.validityEvents ?? []
            if !events.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已核实到期与考核日程")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                    ForEach(events, id: \.identity.stableID) { ev in
                        HStack(spacing: 12) {
                            Text(ev.localDate.isoString)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(DRColor.ink)
                                .monospacedDigit()
                                .frame(width: 86, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ev.title)
                                    .font(.system(size: 13, weight: .medium))
                                Text(ev.detailSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(DRColor.dim)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func walletBottomDock(_ detail: EntitlementDetailProjection) -> some View {
        let ent = detail.entitlement
        switch ent.family {
        case .allowancePool:
            ActionDockBar {
                Button("校准余额") { showCalibrationSheet = true }
                    .buttonStyle(.drSecondary)
                if let balance = detail.remainingBalance, balance.minorUnits > 0 {
                    Button("记录使用") { showDeductionSheet = true }
                        .buttonStyle(.drPrimary)
                }
            }

        case .pointsMilesAccount:
            ActionDockBar {
                Button("校准里程") { showCalibrationSheet = true }
                    .buttonStyle(.drPrimary)
            }

        case .voucherInstance where canMarkWalletVoucherUsed(ent):
            ActionDockBar {
                Button("标记已用") { confirmMarkUsed = true }
                    .buttonStyle(.drSecondary)
                if ent.credentialCode != nil {
                    Button("查看券码") { showCredentialSheet = true }
                        .buttonStyle(.drPrimary)
                }
            }

        default:
            if ent.state == .claimable {
                ActionDockBar {
                    if let rawURL = ent.entryURL, let url = URL(string: rawURL),
                       let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
                        EntrySplitActionControl(entry: OfferEntry(label: "打开领取页", kind: .url, value: rawURL, purpose: .claim),
                                                onCopied: { message, link in store.showToast(message, openURL: link) })
                    }
                    Button("我已领取") { confirmClaim = true }
                        .buttonStyle(.drPrimary)
                        .confirmationDialog("确认已领取？", isPresented: $confirmClaim, titleVisibility: .visible) {
                            Button("确认领取") {
                                performWalletWrite {
                                    try store.recordManualClaim(entitlementId: ent.id, expectedPayoutDeadline: nil)
                                }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text(ent.title)
                        }
                }
            } else if ent.state == .promised {
                ActionDockBar {
                    Button("确认已到账") { showDeliverySheet = true }
                    .buttonStyle(.drPrimary)
                }
            }
        }
    }

    private func performWalletWrite(_ write: () throws -> Void) {
        do {
            try write()
            store.scheduleNotificationReconcile()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func stateDisplayText(_ st: EntitlementState) -> String {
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
}

private func walletDateDisplay(_ raw: String) -> String {
    switch CalendarPlanner.parseDeadline(raw) {
    case .dateOnly(let day): return day.isoString
    case .timed(let date):
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    case nil: return raw
    }
}

private func canMarkWalletVoucherUsed(_ entitlement: EntitlementRecord) -> Bool {
    entitlement.family == .voucherInstance && entitlement.state == .available && entitlement.rewardMetadata.pairing == nil
}

private func canToggleWalletMute(_ entitlement: EntitlementRecord) -> Bool {
    [.available, .claimable, .promised].contains(entitlement.state)
        && (entitlement.expiresAt != nil || entitlement.expectedPayoutDeadline != nil || entitlement.family == .pointsMilesAccount)
}

private func logKindTitle(_ entry: EntitlementLogEntry) -> String {
    switch (entry.kind, entry.origin) {
    case (.balanceCheckpoint, _): return "官方余额快照"
    case (.calibration, _): return "手动余额校准"
    case (.grant, _): return "权益发放"
    case (.use, .official): return "已确认核销回执"
    case (.use, .manualMac): return "手动记录使用"
    case (.use, .airlineAPI): return "航司同步扣减"
    }
}

private func logDeltaDisplay(_ entry: EntitlementLogEntry) -> String {
    let quantity = ScaledQuantity(minorUnits: entry.deltaMinorUnits, unit: entry.unit).formattedString
    return entry.kind == .grant ? "+\(quantity)" : quantity
}

// MARK: - Wallet Detail Sheets (Pool Deduction, Calibration, Full Ledger, Copy-First Voucher QR, Holding Profile)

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
            HStack {
                Text("记录使用")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            if let balance = detail.remainingBalance {
                HStack(spacing: 8) {
                    ForEach([50, 100, 200] as [Int64], id: \.self) { minorUnits in
                        let preset = ScaledQuantity(minorUnits: minorUnits, unit: balance.unit)
                        Button(preset.formattedString) {
                            amountText = NSDecimalNumber(decimal: preset.decimalValue).stringValue
                        }
                        .buttonStyle(deduction == preset ? .drCompactSecondary : .drCompactNeutral)
                        .disabled(minorUnits > balance.minorUnits)
                    }
                    Spacer()
                }
            }

            TextField("扣减数量", text: $amountText)
                .textFieldStyle(.roundedBorder)

            if let deduction, let balance = detail.remainingBalance {
                let remaining = ScaledQuantity(minorUnits: balance.minorUnits - deduction.minorUnits, unit: balance.unit)
                Text("扣减后预计剩余：\(remaining.formattedString)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }.buttonStyle(.drNeutral)
                Spacer()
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
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(DRColor.paper)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(detail.entitlement.family == .pointsMilesAccount ? "校准里程" : "校准余额")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            TextField("输入当前实际剩余数量", text: $balanceText)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }.buttonStyle(.drNeutral)
                Spacer()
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
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(DRColor.paper)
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
            HStack {
                Text("全部变动记录")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(detail.activeLogs, id: \.id) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(logKindTitle(entry))
                                    .font(.system(size: 13.5, weight: .medium))
                                Text(String(entry.effectiveAt.prefix(10)))
                                    .font(.system(size: 12))
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Text(logDeltaDisplay(entry))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(entry.kind == .use ? DRColor.gold : DRColor.ink)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 10)
                        Rectangle().fill(DRColor.line).frame(height: 1)
                    }
                }
            }
            .frame(maxHeight: 340)
        }
        .padding(20)
        .frame(width: 420)
        .background(DRColor.paper)
    }
}

/// Copy-first Credential Sheet matching `credential` in `docs/design/panels.js` + `design.css`.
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

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("核销券码")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Text("\(entitlement.title) · \(entitlement.valueDisplay)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DRColor.ink)

            if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 196) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 184, height: 184)
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text("可供手机扫码核销")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
            }

            Text(code)
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(DRColor.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                copyTextToPasteboard(code)
                copied = true
            } label: {
                Label(copied ? "已复制券码" : "复制券码", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.drPrimary)

            if entitlement.state == .available {
                Button("标记已使用") {
                    confirmMarkUsed = true
                }
                .buttonStyle(.drSecondary)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(DRColor.paper)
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
            HStack {
                Text("确认权益到账")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }
            Text(entitlement.title)
                .foregroundStyle(DRColor.dim)
            TextField("券码（选填）", text: $code)
                .textFieldStyle(.roundedBorder)
            TextField("有效期（YYYY-MM-DD，选填）", text: $expiry)
                .textFieldStyle(.roundedBorder)
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }
            HStack {
                Button("取消") { dismiss() }.buttonStyle(.drNeutral)
                Spacer()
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
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(DRColor.paper)
    }
}

/// Editable Card / Account Profile Sheet matching `card` in `docs/design/panels.js` (with swap/disable impact info).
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

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IssuerMarkView(issuer: holding.institution, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(holding.kind == .account ? "账户资料" : "卡片资料")
                        .font(.system(size: 17, weight: .semibold))
                    Text(holding.institution)
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Form {
                TextField("名称", text: $name)
                TextField(holding.kind == .account ? "会员号 / 尾号（选填）" : "卡号后四位（选填）", text: $last4)
                TextField("地区 / 备注（选填）", text: $region)
            }
            .formStyle(.grouped)

            Button("查看换卡或停用影响 ›") {
                showImpactAlert = true
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }.buttonStyle(.drNeutral)
                Spacer()
                Button("保存资料") {
                    let suffix = last4.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !suffix.isEmpty {
                        let digits = "0123456789"
                        if holding.kind == .card {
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
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DRColor.paper)
        .alert("换卡或停用影响", isPresented: $showImpactAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("修改尾号不会影响历史已记录流水；若停用此卡，共享权益池余额会在其余有效卡片下继续保留，独立券码不受影响。")
        }
    }
}
