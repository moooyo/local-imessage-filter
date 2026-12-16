import DealRadarCore
import SwiftUI

/// Deduplicated summary strip reinforcing that shared pools are counted once across linked cards.
public struct WalletSummaryHeaderView: View {
    let metrics: WalletSummaryMetrics

    public init(metrics: WalletSummaryMetrics) {
        self.metrics = metrics
    }

    public var body: some View {
        HStack(spacing: 12) {
            metricTile(title: "共享池余额（按实计一次）", value: metrics.deduplicatedPoolPoints.formattedString)
            Divider().frame(height: 28)
            metricTile(title: "可用单张券", value: "\(metrics.availableVoucherCount) 张")
            Divider().frame(height: 28)
            metricTile(title: "可兑换里程", value: metrics.redeemableMiles.formattedString)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Unified Wallet mode switcher (`按卡片 / 账户` vs `按到期`) + 8-state status filter chips.
public struct WalletHeaderControlsView: View {
    @Bindable var store: SyntheticWorkspaceStore

    public init(store: SyntheticWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("卡包视图", selection: $store.walletDisplayMode) {
                ForEach(WalletDisplayMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(WalletStatusFilter.allCases) { status in
                        Button(status.title) {
                            store.selectedWalletStatus = status
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(store.selectedWalletStatus == status ? .accentColor : .secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Wallet row rendered under a holding group or Independent Benefits, with context menu.
public struct WalletEntitlementRowView: View {
    let row: WalletEntitlementRow
    let store: SyntheticWorkspaceStore?

    public init(row: WalletEntitlementRow, store: SyntheticWorkspaceStore? = nil) {
        self.row = row
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.entitlement.title)
                    .font(.headline)
                    .lineLimit(1)
                if row.entitlement.muted {
                    Image(systemName: "bell.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("已静音通知")
                }
                Spacer(minLength: 4)
                Text(row.displayValue)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                EntitlementStateBadge(state: row.entitlement.state)
                if row.entitlement.family == .allowancePool && row.sharedCardCount > 1 {
                    SemanticTag("\(row.sharedCardCount) 张卡共享", systemImage: "square.stack.3d.up", tone: .accent)
                }
                if let expiry = row.expiryDisplay {
                    Text(expiry)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if let latest = row.latestChangeText {
                Text(latest)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 3)
        .contextMenu {
            if let store {
                Button {
                    try? store.toggleEntitlementMute(id: row.entitlement.id)
                } label: {
                    Label(row.entitlement.muted ? "恢复到期提醒" : "静音到期提醒", systemImage: row.entitlement.muted ? "bell" : "bell.slash")
                }

                if row.entitlement.family == .voucherInstance, row.entitlement.state == .available {
                    if let code = row.entitlement.credentialCode {
                        Button {
                            copyTextToPasteboard(code)
                        } label: {
                            Label("复制券码", systemImage: "doc.on.doc")
                        }
                    }
                    Button {
                        _ = try? store.markVoucherUsed(entitlementId: row.entitlement.id)
                    } label: {
                        Label("标记已使用", systemImage: "checkmark.circle")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    _ = try? store.softDeleteEntitlement(id: row.entitlement.id)
                } label: {
                    Label("移入回收站", systemImage: "trash")
                }
            }
        }
    }
}

/// Strictly dated row for Wallet `按到期` mode (non-airline dated items + split verified airline validity events).
public struct WalletExpiryRowView: View {
    let row: WalletExpiryRow

    public init(row: WalletExpiryRow) {
        self.row = row
    }

    public var body: some View {
        HStack(spacing: 8) {
            IssuerMarkView(issuer: row.issuer, size: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if row.isMuted {
                        Image(systemName: "bell.slash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(row.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(row.localDate.year == 2026 ? "" : "\(row.localDate.year)/")\(row.localDate.month)/\(row.localDate.day)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .monospacedDigit()
                if case .airlineValidity(let air) = row.source {
                    SemanticTag(
                        air.kind == .redeemableExpiry ? "可兑换" : "定级",
                        tone: air.kind == .redeemableExpiry ? .warning : .accent
                    )
                } else if let state = row.state {
                    EntitlementStateBadge(state: state)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Unified Wallet detail view supporting shared-pool custom deduction & calibration,
/// copy-first voucher credential sheet, 1A voucher pairing, manual claim/grant transitions,
/// card profile editing, mute, soft-delete, and airline member details.
public struct WalletDetailView: View {
    let store: SyntheticWorkspaceStore
    let entitlementId: String
    let contextHoldingId: String?

    @State private var selectedDeductionMinorUnits: Int64 = 50 // 0.50 points default
    @State private var customDeductionText = ""
    @State private var showFullLedger = false
    @State private var errorMessage: String?

    @State private var showCalibrationSheet = false
    @State private var showCredentialSheet = false
    @State private var editingHolding: IdentifiableHolding?
    @State private var showDeliverySheet = false
    @State private var deliveryCode = ""
    @State private var deliveryExpiry = "2027-01-31"
    @State private var showAirlinePopover = false

    public init(
        store: SyntheticWorkspaceStore,
        entitlementId: String,
        contextHoldingId: String? = nil
    ) {
        self.store = store
        self.entitlementId = entitlementId
        self.contextHoldingId = contextHoldingId
    }

    public var body: some View {
        Group {
            if let detail = store.entitlementDetail(
                entitlementId: entitlementId,
                contextHoldingId: contextHoldingId
            ) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        headerCard(detail)

                        switch detail.entitlement.family {
                        case .allowancePool:
                            sharedPoolSection(detail)
                        case .voucherInstance:
                            voucherSection(detail)
                        case .pointsMilesAccount:
                            airlineMilesSection(detail)
                        case .recurringClaimRight, .membershipStatus, .standingPrivilege:
                            claimOrStandingSection(detail)
                        }

                        linkedCardsSection(detail)
                    }
                    .padding(16)
                }
                .navigationTitle(detail.entitlement.title)
                .sheet(isPresented: $showCalibrationSheet) {
                    BalanceCalibrationSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showCredentialSheet) {
                    VoucherCredentialSheet(store: store, detail: detail)
                }
                .sheet(item: $editingHolding) { wrapped in
                    HoldingProfileEditorSheet(store: store, holding: wrapped.holding)
                }
                .sheet(isPresented: $showDeliverySheet) {
                    ManualDeliverySheet(
                        store: store,
                        entitlement: detail.entitlement,
                        code: $deliveryCode,
                        expiry: $deliveryExpiry
                    )
                }
            } else {
                ContentUnavailableView(
                    "请选择权益",
                    systemImage: "creditcard",
                    description: Text("在卡包中选择共享池、单张券或航司里程以查看详情与操作。")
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

    private func headerCard(_ detail: EntitlementDetailProjection) -> some View {
        QuietCard {
            HStack(spacing: 8) {
                IssuerMarkView(issuer: detail.entitlement.issuer, size: 28)
                Text(detail.entitlement.issuer)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                SemanticTag(walletFamilyDisplay(detail.entitlement.family), tone: .neutral)
                Spacer()
                EntitlementStateBadge(state: detail.entitlement.state)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(detail.remainingBalance?.formattedString ?? detail.entitlement.valueDisplay)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                Spacer()
                HStack(spacing: 6) {
                    Button {
                        try? store.toggleEntitlementMute(id: detail.entitlement.id)
                    } label: {
                        Label(
                            detail.entitlement.muted ? "已静音" : "静音提醒",
                            systemImage: detail.entitlement.muted ? "bell.slash.fill" : "bell"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(role: .destructive) {
                        _ = try? store.softDeleteEntitlement(id: detail.entitlement.id)
                    } label: {
                        Label("移入回收站", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 12) {
                if let exp = detail.entitlement.expiresAt {
                    Label("有效期至 \(exp)", systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let payout = detail.entitlement.expectedPayoutDeadline {
                    Label("最晚发放 \(payout)", systemImage: "clock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let est = detail.entitlement.rewardMetadata.estimatedPayoutDate {
                    Label("预计发放 \(est)（仅供参考）", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func sharedPoolSection(_ detail: EntitlementDetailProjection) -> some View {
        let currentMinor = detail.remainingBalance?.minorUnits ?? 0
        let unit = detail.remainingBalance?.unit ?? .points
        let parsedCustom = Double(customDeductionText.trimmingCharacters(in: .whitespacesAndNewlines))
        let activeMinor = parsedCustom.map { ScaledQuantity(double: $0, unit: unit).minorUnits } ?? selectedDeductionMinorUnits
        let canDeduct = activeMinor > 0 && activeMinor <= currentMinor
        let previewRemaining = max(0, currentMinor - activeMinor)
        let previewQty = ScaledQuantity(minorUnits: previewRemaining, unit: unit)

        return VStack(alignment: .leading, spacing: 12) {
            QuietCard {
                HStack {
                    Text("记录使用与校准（共享额度）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if detail.linkedHoldings.count > 1 {
                        SemanticTag("\(detail.linkedHoldings.count) 张卡共享同一余额", tone: .accent)
                    }
                    Button("校准余额") {
                        showCalibrationSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Text("在任一关联卡片下扣减，都会同步更新所有关联卡片余额，总计只计算一次；余额扣至 0 点后仍保持活跃以便校准与核对明细。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    deductionPresetButton(label: "0.5 点", minorUnits: 50)
                    deductionPresetButton(label: "1 点", minorUnits: 100)
                    deductionPresetButton(label: "1.5 点", minorUnits: 150)
                    TextField("自定义点数", text: $customDeductionText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }

                HStack {
                    Text(
                        canDeduct
                            ? "扣减后预计剩余：\(previewQty.formattedString)"
                            : (currentMinor == 0 ? "当前余额为 0 点，可点右上角「校准余额」调整" : "当前余额不足以扣减所选点数")
                    )
                    .font(.footnote)
                    .foregroundStyle(canDeduct ? Color.secondary : Color.orange)
                    .monospacedDigit()

                    Spacer()

                    Button("确认扣减") {
                        do {
                            _ = try store.deductSharedPool(
                                entitlementId: detail.entitlement.id,
                                minorUnits: activeMinor
                            )
                            customDeductionText = ""
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canDeduct)
                }
            }

            QuietCard {
                DisclosureGroup("使用与余额明细（共 \(detail.activeLogs.count) 条）", isExpanded: $showFullLedger) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(detail.activeLogs, id: \.id) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(logKindTitle(entry))
                                        .font(.footnote.weight(.medium))
                                    Text(String(entry.effectiveAt.prefix(10)))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                Spacer()
                                Text(logDeltaDisplay(entry))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(entry.kind == .use ? Color.orange : Color.primary)
                                    .monospacedDigit()
                            }
                            if entry.id != detail.activeLogs.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    private func deductionPresetButton(label: String, minorUnits: Int64) -> some View {
        Button(label) {
            customDeductionText = ""
            selectedDeductionMinorUnits = minorUnits
        }
        .buttonStyle(.bordered)
        .tint(customDeductionText.isEmpty && selectedDeductionMinorUnits == minorUnits ? .accentColor : .secondary)
        .frame(minHeight: 32)
    }

    private func voucherSection(_ detail: EntitlementDetailProjection) -> some View {
        QuietCard {
            Text("单张券凭证（独立生效与撤销）")
                .font(.subheadline.weight(.semibold))

            if let pairing = detail.entitlement.rewardMetadata.pairing {
                Text(pairing.hasExpiryEvidence ? "券码待核对 · 码上期限尚未对应到单券" : "券码待核对 · 使用记录和到期提醒不变")
                    .font(.subheadline.weight(.semibold))
                Text(detail.entitlement.state == .used ? "请核对哪一个码已使用。" : "请核对哪一个码属于这张未使用的券。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(pairing.codes, id: \.self) { code in
                    LabeledContent("待核对", value: code).font(.subheadline.monospaced())
                }
                Menu("确认本券对应的码") {
                    ForEach(pairing.codes, id: \.self) { code in
                        Button(code) {
                            do { try store.pairVoucherCode(code, basedOn: detail.entitlement) }
                            catch { errorMessage = "券码或使用记录已变化，请重新核对。" }
                        }
                    }
                }
            } else if detail.entitlement.state == .available {
                if let code = detail.entitlement.credentialCode {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("券码凭证")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(code)
                                    .font(.title3.monospaced().weight(.semibold))
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            Button {
                                showCredentialSheet = true
                            } label: {
                                Label("出示券码 / 二维码", systemImage: "qrcode")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }

                Divider()
                HStack {
                    Button {
                        if let code = detail.entitlement.credentialCode {
                            copyTextToPasteboard(code)
                        }
                    } label: {
                        Label("复制券码", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .disabled(detail.entitlement.credentialCode == nil)

                    Spacer()

                    Button("标记已使用") {
                        do {
                            _ = try store.markVoucherUsed(entitlementId: detail.entitlement.id)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.bordered)
                }
            } else if detail.entitlement.state == .promised || detail.entitlement.state == .claimable {
                claimOrDeliveryActions(detail.entitlement)
            } else {
                Text("本券当前状态为「\(stateLabel(detail.entitlement.state))」，券码与二维码已自动隐藏。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func airlineMilesSection(_ detail: EntitlementDetailProjection) -> some View {
        let meta = detail.entitlement.airlineMetadata
        let events = CalendarPlanner.planAirlineValidityEvents(entitlements: [detail.entitlement])
            .sorted { $0.localDate < $1.localDate }

        return QuietCard {
            HStack {
                Text("航司三项独立指标")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("校准里程") {
                    showCalibrationSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("会员时间线") {
                    showAirlinePopover.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showAirlinePopover, arrowEdge: .bottom) {
                    AirlineMemberPopoverView(
                        store: store,
                        institutionKey: IssuerRegistry.canonicalKey(for: detail.entitlement.issuer)
                    )
                    .frame(width: 420, height: 480)
                }
            }

            LabeledContent("可兑换里程", value: detail.remainingBalance?.formattedString ?? detail.entitlement.valueDisplay)
                .font(.subheadline)
                .monospacedDigit()

            if let qMiles = meta.qualifyingMiles {
                LabeledContent("定级里程", value: qMiles.formattedString)
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let qSegs = meta.qualifyingSegments {
                LabeledContent("定级航段", value: qSegs.formattedString.replacingOccurrences(of: "次", with: " 航段"))
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let tier = meta.eliteTier {
                LabeledContent("当前会籍", value: tier)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let tierExp = meta.tierExpiresAt {
                LabeledContent("会籍有效期", value: tierExp.isoString)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if !events.isEmpty {
                Divider()
                Text("已核验到期与定级事件（同日分项展示）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(events, id: \.identity.stableID) { ev in
                    HStack {
                        SemanticTag(
                            ev.kind == .redeemableExpiry ? "可兑换" : "定级",
                            tone: ev.kind == .redeemableExpiry ? .warning : .accent
                        )
                        Text(ev.detailSummary)
                            .font(.footnote)
                            .monospacedDigit()
                        Spacer()
                        Text(ev.localDate.isoString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private func claimOrStandingSection(_ detail: EntitlementDetailProjection) -> some View {
        QuietCard {
            Text("资格与发放流转")
                .font(.subheadline.weight(.semibold))
            Text("待领取与待发放阶段在确认到账前不展示可用券码；记录到账后原阶段转为「已兑现」，新生成独立可用券。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            claimOrDeliveryActions(detail.entitlement)
        }
    }

    @ViewBuilder
    private func claimOrDeliveryActions(_ entitlement: EntitlementRecord) -> some View {
        HStack(spacing: 10) {
            if entitlement.state == .claimable {
                Button("已领取，等待发放") {
                    do {
                        try store.recordManualClaim(entitlementId: entitlement.id, expectedPayoutDeadline: nil)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.bordered)
            }
            if entitlement.state == .claimable || entitlement.state == .promised {
                Button("记录已到账发券…") {
                    deliveryCode = ""
                    showDeliverySheet = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func linkedCardsSection(_ detail: EntitlementDetailProjection) -> some View {
        QuietCard {
            Text("关联卡片与账户")
                .font(.subheadline.weight(.semibold))
            if detail.linkedHoldings.isEmpty {
                Text("独立权益（未绑定具体卡片）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(detail.linkedHoldings, id: \.id) { holding in
                    HStack {
                        IssuerMarkView(issuer: holding.institution, size: 20)
                        Text("\(holding.institution) · \(holding.name)")
                            .font(.footnote)
                        if let last4 = holding.last4 {
                            Text("尾号 \(last4)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        if holding.id == detail.contextHoldingId {
                            SemanticTag("当前入口", tone: .accent)
                        }
                        Button("编辑资料") {
                            editingHolding = IdentifiableHolding(holding: holding)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
    }

    private func stateLabel(_ state: EntitlementState) -> String {
        switch state {
        case .available: return "可用"
        case .claimable: return "待领取"
        case .promised: return "待发放"
        case .used: return "已使用"
        case .expired: return "已过期"
        case .fulfilled: return "已兑现"
        case .credited: return "已入账"
        }
    }

    private func logKindTitle(_ entry: EntitlementLogEntry) -> String {
        switch (entry.kind, entry.origin) {
        case (.balanceCheckpoint, _): return "官方余额快照"
        case (.calibration, _): return "手动校准"
        case (.grant, _): return "权益发放"
        case (.use, .official): return "已确认回执核销"
        case (.use, .manualMac): return "手动扣减"
        case (.use, .airlineAPI): return "航司同步扣减"
        }
    }

    private func logDeltaDisplay(_ entry: EntitlementLogEntry) -> String {
        let absQty = ScaledQuantity(minorUnits: abs(entry.deltaMinorUnits), unit: entry.unit).formattedString
        switch entry.kind {
        case .use: return "−\(absQty)"
        case .grant: return "+\(absQty)"
        case .balanceCheckpoint, .calibration: return absQty
        }
    }
}

// MARK: - Wallet Detail Sheets

/// Copy-first Credential Sheet: primary Copy button, real QR via `QRCodeRenderer`, and secondary confirm-before-mark-used.
private struct VoucherCredentialSheet: View {
    let store: SyntheticWorkspaceStore
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var copied = false
    @State private var confirmMarkUsed = false
    @State private var errorMessage: String?

    var body: some View {
        let code = detail.entitlement.credentialCode ?? ""
        VStack(spacing: 16) {
            HStack {
                IssuerMarkView(issuer: detail.entitlement.issuer, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.entitlement.title)
                        .font(.headline)
                    Text("\(detail.entitlement.issuer) · \(detail.entitlement.valueDisplay)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 180) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .padding(14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
            }

            Text(code)
                .font(.title3.monospaced().weight(.semibold))
                .textSelection(.enabled)

            if let exp = detail.entitlement.expiresAt {
                Text("有效期至 \(exp)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(spacing: 10) {
                Button {
                    copyTextToPasteboard(code)
                    copied = true
                } label: {
                    Label(copied ? "已复制券码" : "复制券码", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if confirmMarkUsed {
                    HStack(spacing: 8) {
                        Button("取消") { confirmMarkUsed = false }
                            .buttonStyle(.bordered)
                        Button("确认标记已使用") {
                            do {
                                _ = try store.markVoucherUsed(entitlementId: detail.entitlement.id)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                } else {
                    Button("核销后标记已用") {
                        confirmMarkUsed = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

private struct BalanceCalibrationSheet: View {
    let store: SyntheticWorkspaceStore
    let detail: EntitlementDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String
    @State private var errorMessage: String?

    init(store: SyntheticWorkspaceStore, detail: EntitlementDetailProjection) {
        self.store = store
        self.detail = detail
        let val = detail.remainingBalance.map { NSDecimalNumber(decimal: $0.decimalValue).doubleValue } ?? 0
        _inputText = State(initialValue: detail.entitlement.family == .pointsMilesAccount ? String(format: "%.0f", val) : String(format: "%.1f", val))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手动校准余额 · \(detail.entitlement.title)")
                .font(.headline)
            Text(
                detail.entitlement.family == .pointsMilesAccount
                    ? "校准可兑换里程后，旧到期批次会标记为待下次官方核验；定级指标不受影响。"
                    : "支持校准至任意非负数值（包括 0 点），校准后会作为新的余额基线保留在明细中。"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            TextField("输入最新实际余额", text: $inputText)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存校准") {
                    let cleaned = inputText.replacingOccurrences(of: ",", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let val = Double(cleaned), val >= 0 else {
                        errorMessage = "请输入有效的非负数值。"
                        return
                    }
                    do {
                        try store.calibrateBalance(entitlementId: detail.entitlement.id, newBalance: val)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

public struct IdentifiableHolding: Identifiable, Hashable, Sendable {
    public let holding: HoldingRecord
    public var id: String { holding.id }
    public init(holding: HoldingRecord) { self.holding = holding }
}

public struct HoldingProfileEditorSheet: View {
    let store: SyntheticWorkspaceStore
    let holding: HoldingRecord
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var last4: String
    @State private var region: String
    @State private var errorMessage: String?

    public init(store: SyntheticWorkspaceStore, holding: HoldingRecord) {
        self.store = store
        self.holding = holding
        _name = State(initialValue: holding.name)
        _last4 = State(initialValue: holding.last4 ?? "")
        _region = State(initialValue: holding.region ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑资料 · \(holding.canonicalInstitution)")
                .font(.headline)
            Form {
                TextField("名称", text: $name)
                TextField("尾号 / 账号后四位", text: $last4)
                TextField("所属地区（选填）", text: $region)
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
                Button("保存") {
                    do {
                        try store.updateHolding(id: holding.id, name: name, last4: last4, region: region)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

private struct ManualDeliverySheet: View {
    let store: SyntheticWorkspaceStore
    let entitlement: EntitlementRecord
    @Binding var code: String
    @Binding var expiry: String
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记录权益到账 · \(entitlement.title)")
                .font(.headline)
            Text("确认到账后，原阶段会自动转为「已兑现」，并在卡包中生成一张新的可用凭证。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField("券码（选填）", text: $code)
                TextField("有效期（YYYY-MM-DD，选填）", text: $expiry)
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
                Button("确认到账") {
                    do {
                        _ = try store.recordManualDelivery(
                            entitlementId: entitlement.id,
                            credentialCode: code,
                            expiresAt: expiry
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
