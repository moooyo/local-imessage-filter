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

/// Wallet row rendered under a holding group or Independent Benefits.
public struct WalletEntitlementRowView: View {
    let row: WalletEntitlementRow

    public init(row: WalletEntitlementRow) {
        self.row = row
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.entitlement.title)
                    .font(.headline)
                    .lineLimit(1)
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
    }
}

/// Unified Wallet detail view supporting shared-pool deduction, voucher usage, and targeted undo.
public struct WalletDetailView: View {
    let store: SyntheticWorkspaceStore
    let entitlementId: String
    let contextHoldingId: String?

    @State private var selectedDeductionMinorUnits: Int64 = 50 // 0.50 points default
    @State private var showFullLedger = false
    @State private var errorMessage: String?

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
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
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
                IssuerMarkView(issuer: detail.entitlement.issuer)
                Text(detail.entitlement.issuer)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                SemanticTag(walletFamilyDisplay(detail.entitlement.family), tone: .neutral)
                Spacer()
                EntitlementStateBadge(state: detail.entitlement.state)
            }

            Text(detail.remainingBalance?.formattedString ?? detail.entitlement.valueDisplay)
                .font(.title2.weight(.bold))
                .monospacedDigit()

            if let exp = detail.entitlement.expiresAt {
                Label("有效期至 \(exp)", systemImage: "calendar")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func sharedPoolSection(_ detail: EntitlementDetailProjection) -> some View {
        let currentMinor = detail.remainingBalance?.minorUnits ?? 0
        let unit = detail.remainingBalance?.unit ?? .points
        let canDeduct = selectedDeductionMinorUnits > 0 && selectedDeductionMinorUnits <= currentMinor
        let previewRemaining = max(0, currentMinor - selectedDeductionMinorUnits)
        let previewQty = ScaledQuantity(minorUnits: previewRemaining, unit: unit)

        return VStack(alignment: .leading, spacing: 12) {
            QuietCard {
                HStack {
                    Text("记录使用（共享额度）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if detail.linkedHoldings.count > 1 {
                        SemanticTag("\(detail.linkedHoldings.count) 张卡共享同一余额", tone: .accent)
                    }
                }

                Text("在任一关联卡片下扣减，都会同步更新所有关联卡片余额，总计只计算一次。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    deductionPresetButton(label: "0.5 点", minorUnits: 50)
                    deductionPresetButton(label: "1 点", minorUnits: 100)
                    deductionPresetButton(label: "1.5 点", minorUnits: 150)
                }

                HStack {
                    Text(
                        canDeduct
                            ? "扣减后预计剩余：\(previewQty.formattedString)"
                            : "当前余额不足以扣减所选点数"
                    )
                    .font(.footnote)
                    .foregroundStyle(canDeduct ? Color.secondary : Color.orange)
                    .monospacedDigit()

                    Spacer()

                    Button("确认扣减") {
                        do {
                            try store.deductSharedPool(
                                entitlementId: detail.entitlement.id,
                                minorUnits: selectedDeductionMinorUnits
                            )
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
            selectedDeductionMinorUnits = minorUnits
        }
        .buttonStyle(.bordered)
        .tint(selectedDeductionMinorUnits == minorUnits ? .accentColor : .secondary)
        .frame(minHeight: 36)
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
                        LabeledContent("示例券码", value: code)
                            .font(.subheadline.monospaced())

                        if let cgImage = QRCodeRenderer.generateCGImage(from: code, dimension: 140) {
                            HStack {
                                Spacer()
                                Image(decorative: cgImage, scale: 1.0)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 140, height: 140)
                                    .padding(10)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                                Spacer()
                            }
                        }
                    }
                }

                Divider()
                HStack {
                    Text("标记已使用后仅影响本券，撤销也只恢复本券。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("标记已使用") {
                        do {
                            try store.markVoucherUsed(entitlementId: detail.entitlement.id)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("本券已使用，券码与二维码已自动隐藏。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func airlineMilesSection(_ detail: EntitlementDetailProjection) -> some View {
        let meta = detail.entitlement.airlineMetadata
        return QuietCard {
            Text("航司三项独立指标")
                .font(.subheadline.weight(.semibold))

            LabeledContent("可兑换里程", value: detail.remainingBalance?.formattedString ?? detail.entitlement.valueDisplay)
                .font(.subheadline)
                .monospacedDigit()

            if let qMiles = meta.qualifyingMiles {
                LabeledContent("定级里程", value: qMiles.formattedString)
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let qSegs = meta.qualifyingSegments {
                LabeledContent("定级航段", value: qSegs.formattedString)
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let tier = meta.eliteTier {
                LabeledContent("当前会籍", value: tier)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !detail.entitlement.buckets.isEmpty {
                Divider()
                Text("近期到期批次")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(detail.entitlement.buckets, id: \.self) { bucket in
                    LabeledContent(
                        bucket.expiresAt?.isoString ?? bucket.label,
                        value: bucket.quantity.formattedString
                    )
                    .font(.footnote)
                    .monospacedDigit()
                }
            }
        }
    }

    private func claimOrStandingSection(_ detail: EntitlementDetailProjection) -> some View {
        QuietCard {
            Text("领取资格说明")
                .font(.subheadline.weight(.semibold))
            Text("待领取资格在确认到账前不展示可用券码，实际券面有效期以发放后为准。")
                .font(.footnote)
                .foregroundStyle(.secondary)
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
                    }
                }
            }
        }
    }

    private func logKindTitle(_ entry: EntitlementLogEntry) -> String {
        switch (entry.kind, entry.origin) {
        case (.balanceCheckpoint, _): return "官方余额快照"
        case (.calibration, _): return "手动校准"
        case (.grant, _): return "权益发放"
        case (.use, .official): return "已确认回执核销"
        case (.use, .manualMac): return "Mac 手动扣减"
        case (.use, .manualIphone): return "iPhone 手动扣减"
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
