import DealRadarCore
import SwiftUI

/// Unified Wallet mode switcher (`按卡片 / 账户 | 按到期`) + `管理` button + soft-fading horizontal 8-state status bar (F11).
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
                    .fixedSize()
                    .accessibilityLabel("卡包视图")

                Spacer()

                if let onOpenManage {
                    Button("管理", action: onOpenManage)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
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
                                .font(DRFont.caption.weight(on ? .semibold : .regular))
                                .foregroundStyle(on ? DRColor.accent : DRColor.dim)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(on ? DRColor.tint : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.trailing, 16)
            }
            .mask(
                HStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 18)
                }
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

/// Compact Wallet row with 32pt soft-blue symbol box.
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
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if row.entitlement.muted {
                        Image(systemName: "bell.slash")
                            .font(DRFont.micro)
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer(minLength: 4)
                    if let compactValue = compactTrailingValue {
                        Text(compactValue)
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if let desc = subtitleLine {
                    Text(desc)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                        .monospacedDigit()
                }

                HStack(spacing: 6) {
                    if row.entitlement.family == .pointsMilesAccount && row.entitlement.airlineMetadata.sessionNeedsReauth {
                        SemanticTag("需重新登录", tone: .warning)
                    } else {
                        EntitlementStateBadge(state: row.entitlement.state)
                    }
                    if let expiry = row.expiryDisplay {
                        Text(expiry)
                            .font(DRFont.caption)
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

    private var formattedRowValue: String {
        if let balance = row.balance, balance.unit == .miles {
            return formattedGroupedQuantity(balance)
        }
        return row.displayValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only render concise metric tokens (e.g. `¥88`, `6 点`, `12,400 里程`) in the trailing slot;
    /// long descriptive summaries fall back to the muted 1-line subtitle instead of squeezing the title.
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
            case .allowancePool: return "square.stack.3d.up"
            case .voucherInstance: return "ticket"
            case .pointsMilesAccount: return "airplane"
            case .membershipStatus: return "person.crop.circle"
            case .standingPrivilege: return "creditcard"
            case .recurringClaimRight: return "gift"
            }
        }()
        return Image(systemName: symbol)
            .font(DRFont.callout.weight(.medium))
            .foregroundStyle(DRColor.accent)
            .frame(width: 32, height: 32)
            .background(isSelected ? DRColor.page : DRColor.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var subtitleLine: String? {
        var parts: [String] = []
        if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
            parts.append("\(row.sharedCardCount) 张卡共享")
        }
        if let latest = row.latestChangeText, !latest.isEmpty {
            parts.append(latest)
        }
        if parts.isEmpty, compactTrailingValue == nil {
            let value = formattedRowValue
            let title = row.entitlement.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && value != title {
                parts.append(value)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Strictly dated row for Wallet `按到期` view with grouped mileage numbers and consistent expiry phrasing (F14, F16).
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
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !expiryAmount.isEmpty && expiryAmount.count <= 14 {
                        Text(expiryAmount)
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if case .airlineValidity(let event) = row.source {
                    Text(event.kind == .redeemableExpiry ? "可兑换里程批次" : row.detail)
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if case .airlineValidity(let air) = row.source {
                        SemanticTag(air.kind == .redeemableExpiry ? "兑换到期" : "定级考核", tone: .warning)
                    } else if let st = row.state {
                        EntitlementStateBadge(state: st)
                    }
                    Text("\(row.localDate.isoString) 到期")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                    if row.isMuted {
                        Text("· 已静音")
                            .font(DRFont.caption)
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
        if let miles = event.redeemableMiles { return "\(formattedGroupedQuantity(miles))到期" }
        let count = [event.qualifyingMilesRolloff, event.qualifyingSegmentsRolloff].compactMap { $0 }.count
        return count == 0 ? "本期考核截止" : "定级变化 \(count) 项"
    }
}

/// Editorial Wallet Detail view with floating Liquid Glass dock (D2A), honest stale-login badge (F14),
/// deduplicated airline schedule copy (F14), and interactive mute switch (F16).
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
                let isStaleAirline = detail.entitlement.family == .pointsMilesAccount
                    && detail.entitlement.airlineMetadata.sessionNeedsReauth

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
                                    // F14: Never show green "可用" alongside an expired-login warning banner.
                                    if isStaleAirline {
                                        SemanticTag("需重新登录", tone: .warning)
                                    } else {
                                        EntitlementStateBadge(state: detail.entitlement.state)
                                    }
                                    walletItemMenu(detail.entitlement)
                                }
                            }

                            Text(detail.entitlement.title)
                                .font(DRFont.detailTitle)
                                .foregroundStyle(DRColor.ink)
                                .padding(.top, 18)

                            if detail.entitlement.family == .allowancePool || detail.entitlement.family == .pointsMilesAccount {
                                let balanceLayout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                                let balanceText: String = {
                                    if let rem = detail.remainingBalance {
                                        return rem.unit == .miles ? formattedGroupedQuantity(rem) : rem.formattedString
                                    }
                                    return detail.entitlement.valueDisplay
                                }()
                                balanceLayout {
                                    Text(balanceText)
                                        .accessibilityIdentifier("wallet.detail.balance")
                                        .font(DRFont.heroMetric)
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                    if detail.entitlement.family == .allowancePool && detail.linkedHoldings.count > 1 {
                                        SemanticTag("\(detail.linkedHoldings.count) 张卡共享", tone: .accent)
                                    }
                                }
                                .padding(.top, 8)
                            } else {
                                let trimmedValue = detail.entitlement.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                                let trimmedTitle = detail.entitlement.title.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmedValue.isEmpty && trimmedValue != trimmedTitle {
                                    Text(trimmedValue)
                                        .font(trimmedValue.count > 18 ? DRFont.callout : DRFont.sheetTitle)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                        .padding(.top, 6)
                                }
                            }

                            if detail.entitlement.family == .allowancePool, detail.remainingBalance?.minorUnits == 0 {
                                Label("余额已用完，可随时校准或查看流水。", systemImage: "info.circle")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .padding(.top, 12)
                            }

                            if detail.entitlement.family == .pointsMilesAccount {
                                airlineDetailSection(detail)
                                    .padding(.top, 14)
                            }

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
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .padding(.top, 10)
                            }

                            if detail.entitlement.family == .voucherInstance,
                               let pairing = detail.entitlement.rewardMetadata.pairing {
                                EditorialSectionHeading("核对券码")
                                    .padding(.top, 12)
                                Text(detail.entitlement.state == .used ? "请选择已使用的券码。" : "请选择属于这张券的券码。")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                Menu("确认本券对应的码") {
                                    ForEach(pairing.codes, id: \.self) { code in
                                        Button(code) {
                                            performWalletWrite { try store.pairVoucherCode(code, basedOn: detail.entitlement) }
                                        }
                                    }
                                }
                                .padding(.top, 4)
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

                            // F16: Explicit interactive Toggle so mute state and affordance are unmistakable.
                            if canToggleWalletMute(detail.entitlement) {
                                Toggle(isOn: Binding(
                                    get: { detail.entitlement.muted },
                                    set: { _ in performWalletWrite { try store.toggleEntitlementMute(id: detail.id) } }
                                )) {
                                    Label("静音此权益到期提醒", systemImage: detail.entitlement.muted ? "bell.slash" : "bell")
                                        .font(DRFont.footnote.weight(.medium))
                                        .foregroundStyle(DRColor.ink)
                                }
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .drElevatedCard(cornerRadius: 11)
                                .padding(.top, 18)
                            }
                        }
                        .padding(.horizontal, isCompact ? 16 : 30)
                        .padding(.top, 20)
                        .padding(.bottom, 28)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollEdgeEffectStyle(.soft, for: .bottom)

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
            CircularMenuButton(help: "权益操作") {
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
            }
        }
    }

    private func latestLedgerSection(_ latest: EntitlementLogEntry) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("最近变动")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.dim)
                Spacer()
                Button { showLedgerSheet = true } label: {
                    HStack(spacing: 4) {
                        Text("全部流水")
                        Image(systemName: "chevron.right").font(DRFont.micro.weight(.semibold))
                    }
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 6)

            HStack(alignment: .center, spacing: 8) {
                if isCompact {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(logKindTitle(latest))
                            .font(DRFont.callout.weight(.medium))
                            .foregroundStyle(DRColor.ink)
                        Text(walletDateDisplay(latest.effectiveAt))
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                } else {
                    Text(logKindTitle(latest))
                        .font(DRFont.callout.weight(.medium))
                        .foregroundStyle(DRColor.ink)
                    Text(walletDateDisplay(latest.effectiveAt))
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer()
                Text(logDeltaDisplay(latest))
                    .font(DRFont.calloutStrong)
                    .foregroundStyle(latest.kind == .use ? DRColor.gold : DRColor.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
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
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)
                    Spacer()
                    if let airlineAction {
                        Button { airlineAction(detail.id) } label: {
                            HStack(spacing: 4) {
                                Text("账户速览")
                                Image(systemName: "chevron.right").font(DRFont.micro.weight(.semibold))
                            }
                            .font(DRFont.footnoteStrong)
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
                    .font(DRFont.callout.weight(.medium))
                    .foregroundStyle(DRColor.ink)
                Text(holding.institution)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
            Spacer()
            if isInteractive {
                Image(systemName: "chevron.right")
                    .font(DRFont.captionStrong)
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
        EditorialKVRow("定级里程", value: meta.qualifyingMiles.map(formattedGroupedQuantity) ?? "未刷新")
        EditorialKVRow("定级航段", value: meta.qualifyingSegments.map(formattedSegments) ?? "未刷新")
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
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.gold)
                Spacer(minLength: 6)
                if let onOpenAirlineMember {
                    Button("查看账户") { onOpenAirlineMember(detail.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
            .padding(12)
            .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.gold.opacity(0.28), lineWidth: 0.75)
            }
        } else {
            if meta.redeemableBatchesPendingVerification {
                Text("可兑换里程已更新，兑换批次待官方核实。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
            let events = store.airlineAccounts(forInstitutionKey: IssuerRegistry.canonicalKey(for: detail.entitlement.issuer))
                .first(where: { $0.id == detail.id })?.validityEvents ?? []
            if !events.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已核实到期与考核日程")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)
                    ForEach(events, id: \.identity.stableID) { ev in
                        HStack(spacing: 12) {
                            Text(ev.localDate.isoString)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                                .monospacedDigit()
                                .frame(width: 88, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                // F14: Clean deduplicated event title + grouped mileage subtitle.
                                Text(airlineEventShortTitle(ev))
                                    .font(DRFont.callout.weight(.medium))
                                    .foregroundStyle(DRColor.ink)
                                if let detailLine = airlineEventSubtitle(ev) {
                                    Text(detailLine)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                }
                            }
                            Spacer()
                        }
                        .padding(11)
                        .drElevatedCard(cornerRadius: 10)
                    }
                }
            }
        }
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
    let scaled = ScaledQuantity(minorUnits: entry.deltaMinorUnits, unit: entry.unit)
    let quantity = entry.unit == .miles ? formattedGroupedQuantity(scaled) : scaled.formattedString
    return entry.kind == .grant ? "+\(quantity)" : quantity
}

// MARK: - Wallet Detail Sheets (D4A, F5, F16)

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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(deduction == preset ? DRColor.accent : nil)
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
                    .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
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
                    .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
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
            Text("全部变动记录")
                .font(DRFont.sheetTitle)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(detail.activeLogs, id: \.id) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(logKindTitle(entry))
                                    .font(DRFont.callout.weight(.medium))
                                Text(walletDateDisplay(entry.effectiveAt))
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Text(logDeltaDisplay(entry))
                                .font(DRFont.calloutStrong)
                                .foregroundStyle(entry.kind == .use ? DRColor.gold : DRColor.ink)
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
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Copy-first Credential Sheet with scan-safe pure white QR quiet zone, unified "标记已用" copy, and balanced controls (D4A, F16).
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
                    .font(DRFont.sheetTitle)
                Spacer()
            }

            Text("\(entitlement.title) · \(entitlement.valueDisplay)")
                .font(DRFont.subheadlineStrong)
                .foregroundStyle(DRColor.ink)

            if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 196) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 184, height: 184)
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text("可供手机扫码核销")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }

            Text(code)
                .font(DRFont.code)
                .tracking(1.2)
                .foregroundStyle(DRColor.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .drElevatedCard(cornerRadius: 10)

            VStack(spacing: 8) {
                Button {
                    copyTextToPasteboard(code)
                    copied = true
                } label: {
                    Label(copied ? "已复制券码" : "复制券码", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

                if entitlement.state == .available {
                    Button {
                        confirmMarkUsed = true
                    } label: {
                        Text("标记已用")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 340)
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
            .padding(12)
            .drElevatedCard(cornerRadius: 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }
            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// Editable Card / Account Profile Sheet with aligned bordered inputs and accurate card vs account impact copy (D4A, F5).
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
                IssuerMarkView(issuer: holding.institution, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isCard ? "卡片资料" : "账户资料")
                        .font(DRFont.sheetTitle)
                    Text(holding.institution)
                        .font(DRFont.caption)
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
            .drElevatedCard(cornerRadius: 12)

            Button(isCard ? "查看换卡或停用影响 ›" : "查看停用或变更账户影响 ›") {
                showImpactAlert = true
            }
            .font(DRFont.footnote.weight(.medium))
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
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
