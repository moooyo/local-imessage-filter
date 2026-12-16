import DealRadarCore
import SwiftUI

/// Pending actions projection (Mac toolbar popover / iPhone bottom sheet).
/// Mac includes ambiguous personal receipt confirmation; iPhone excludes Mac-only receipts.
public struct PendingPanelView: View {
    let store: SyntheticWorkspaceStore
    let onSelectOffer: (String) -> Void
    let onSelectEntitlement: (String) -> Void
    let onClose: (() -> Void)?

    @State private var errorMessage: String?
    @State private var periods: [String: String] = [:]
    @State private var holdings: [String: String] = [:]
    @State private var slots: [String: String] = [:]
    @State private var cycles: [String: EnrollmentCycle] = [:]

    public init(
        store: SyntheticWorkspaceStore,
        onSelectOffer: @escaping (String) -> Void,
        onSelectEntitlement: @escaping (String) -> Void,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.onSelectOffer = onSelectOffer
        self.onSelectEntitlement = onSelectEntitlement
        self.onClose = onClose
    }

    public var body: some View {
        let projection = store.pendingProjection()

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("7 日内待办")
                    .font(.headline)
                if projection.badgeCount > 0 {
                    SemanticTag("\(projection.badgeCount) 项", tone: .accent)
                }
                Spacer()
                if let onClose {
                    Button("关闭") {
                        onClose()
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if projection.isEmpty {
                ContentUnavailableView(
                    "暂无待办",
                    systemImage: "checkmark.circle",
                    description: Text("7 日内没有需要处理的回执、截止或到期项。")
                )
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !projection.receipts.isEmpty {
                            receiptsSection(projection.receipts)
                        }
                        if !projection.deadlineItems.isEmpty {
                            pendingItemsSection(title: "即将截止的跟踪活动", items: projection.deadlineItems)
                        }
                        if !projection.expiryItems.isEmpty {
                            pendingItemsSection(title: "即将到期的卡包权益", items: projection.expiryItems)
                        }
                        if !store.capabilities.canConfirmReceipts {
                            Text("注：模糊回执归属与核销确认仅在 Mac 端处理，不计入 iPhone 待办角标。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(14)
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

    private func receiptsSection(_ receipts: [SyntheticPendingReceipt]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待核对回执（Mac）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                SemanticTag("\(receipts.count) 条", tone: .warning)
            }

            ForEach(receipts) { receipt in
                QuietCard {
                    HStack {
                        Text(receipt.headline)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(receipt.receivedDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text(receipt.rawExcerpt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    receiptActionButtons(for: receipt)
                }
            }
        }
    }

    private struct CandidatePeriodChoice: Identifiable {
        let detail: OfferDetailProjection
        let cycleKey: String
        let state: PeriodControlState

        var id: String { detail.id }
    }

    struct PeriodControlState: Equatable {
        let activeCycle: EnrollmentCycle?
        let needsCycleVerification: Bool
        let needsManualInput: Bool
        let effectivePeriod: String?
        let isPeriodValid: Bool
        let placeholder: String
    }

    static func cycleLabel(_ cycle: EnrollmentCycle) -> String {
        switch cycle {
        case .daily: return "按日（YYYY-MM-DD）"
        case .weekly: return "每周（YYYY-W51）"
        case .monthly: return "每月（YYYY-MM）"
        case .quarterly: return "每季度（YYYY-Q4）"
        case .yearly: return "每年（YYYY）"
        case .oneTime: return "一次性（整个活动）"
        }
    }

    static func periodPlaceholder(for cycle: EnrollmentCycle?) -> String {
        switch cycle {
        case .daily: return "回执期次，例如 2026-12-15"
        case .weekly: return "回执期次，例如 2026-W51"
        case .monthly, .none: return "回执期次，例如 2026-12"
        case .quarterly: return "回执期次，例如 2026-Q4"
        case .yearly: return "回执期次，例如 2026"
        case .oneTime: return "one_time"
        }
    }

    /// Evaluates cycle verification and period granularity requirements for Mac receipt review.
    static func periodControlState(
        modelPeriod: String?,
        manualInput: String?,
        selectedCycle: EnrollmentCycle? = nil,
        hasExistingParticipation: Bool = false,
        category: FactCategory = .enrollment,
        for offer: OfferRecord
    ) -> PeriodControlState {
        var previewOffer = offer
        if let selectedCycle {
            var rules = previewOffer.planningRules ?? OfferPlanningRules()
            rules.enrollmentCycle = selectedCycle
            previewOffer.planningRules = rules
        }
        let activeCycle = previewOffer.planningRules?.enrollmentCycle
        let trimmedModel = modelPeriod?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitModel = trimmedModel?.isEmpty == false ? trimmedModel : nil
        let needsCycleVerification = CalendarPlanner.requiresVerifiedEnrollmentCycle(
            for: offer,
            explicitPeriod: explicitModel,
            hasExistingParticipation: hasExistingParticipation,
            category: category
        )
        let needsManualInput: Bool
        let effectivePeriod: String?
        if let explicitModel, CalendarPlanner.isValidReceiptPeriod(explicitModel, for: previewOffer, category: category) {
            needsManualInput = false
            effectivePeriod = explicitModel
        } else if category == .enrollment && activeCycle == .oneTime {
            needsManualInput = false
            effectivePeriod = "one_time"
        } else {
            needsManualInput = true
            let trimmedManual = manualInput?.trimmingCharacters(in: .whitespacesAndNewlines)
            effectivePeriod = trimmedManual?.isEmpty == false ? trimmedManual : nil
        }
        let isPeriodValid: Bool
        if needsCycleVerification && selectedCycle == nil {
            isPeriodValid = false
        } else if let effectivePeriod {
            isPeriodValid = CalendarPlanner.isValidReceiptPeriod(effectivePeriod, for: previewOffer, category: category)
        } else {
            isPeriodValid = false
        }
        return PeriodControlState(
            activeCycle: activeCycle,
            needsCycleVerification: needsCycleVerification,
            needsManualInput: needsManualInput,
            effectivePeriod: effectivePeriod,
            isPeriodValid: isPeriodValid,
            placeholder: periodPlaceholder(for: activeCycle)
        )
    }

    private func selection(_ entries: Binding<[String: String]>, for id: String) -> Binding<String> {
        Binding(get: { entries.wrappedValue[id] ?? "" }, set: { entries.wrappedValue[id] = $0 })
    }

    private func cycleSelection(for key: String) -> Binding<EnrollmentCycle?> {
        Binding(get: { cycles[key] }, set: { cycles[key] = $0 })
    }

    static func poolReceiptButtonTitle(poolTitle: String, target: ReceiptTargetKind) -> String {
        switch target {
        case .sharedPoolUsage(let quantity):
            return "记入\(poolTitle)（扣减 \(quantity.formattedString)）"
        case .sharedPoolBalanceCheckpoint(let balance):
            return "记入\(poolTitle)（余额更新为 \(balance.formattedString)）"
        case .campaignCandidates:
            return poolTitle
        }
    }

    @ViewBuilder
    private func receiptActionButtons(for receipt: SyntheticPendingReceipt) -> some View {
        switch receipt.targetKind {
        case .sharedPoolUsage, .sharedPoolBalanceCheckpoint:
            VStack(alignment: .leading, spacing: 8) {
                if receipt.pendingFact.candidateEntitlementIds.isEmpty {
                    Text("当前暂无符合条件的共享权益池，绑定有效卡片后可刷新候选，或忽略该回执。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(receipt.pendingFact.candidateEntitlementIds, id: \.self) { id in
                        if let pool = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement {
                            Button(Self.poolReceiptButtonTitle(poolTitle: pool.title, target: receipt.targetKind)) {
                                confirm(receiptId: receipt.id, choice: .applySharedPoolUsage(entitlementId: id))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                Button("忽略") {
                    confirm(receiptId: receipt.id, choice: .ignore)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .campaignCandidates(let offerIds):
            let item = receipt.pendingFact
            let cards = store.holdings.filter { card in
                card.kind == .card && (item.candidateHoldingIds.contains(card.id) ||
                    card.canonicalInstitution == IssuerRegistry.canonicalName(for: item.fact.issuer)) &&
                    (item.fact.cardLast4 == nil || card.last4?.filter(\.isNumber) == item.fact.cardLast4?.filter(\.isNumber))
            }
            let canBind = !item.conflictsWithSelection && item.candidateEntitlementIds.isEmpty
            let candidateDetails = (canBind ? offerIds : []).compactMap { store.offerDetail(offerId: $0) }
            let trimmedModelPeriod = item.fact.period?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawModelPeriod = trimmedModelPeriod?.isEmpty == false ? trimmedModelPeriod : nil
            let candidateStates: [CandidatePeriodChoice] = candidateDetails.map { detail in
                let cycleKey = receipt.id + ":" + detail.id
                let manualPeriod = periods[receipt.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let existingMatch = !manualPeriod.isEmpty && store.hasParticipation(offerId: detail.id, periodKey: manualPeriod)
                let state = Self.periodControlState(
                    modelPeriod: rawModelPeriod,
                    manualInput: periods[receipt.id],
                    selectedCycle: cycles[cycleKey],
                    hasExistingParticipation: existingMatch,
                    category: item.fact.category,
                    for: detail.offer
                )
                return CandidatePeriodChoice(detail: detail, cycleKey: cycleKey, state: state)
            }
            let needsManualPeriod = candidateStates.contains { $0.state.needsManualInput }
            let activePlaceholder = candidateStates.first(where: { $0.state.needsManualInput })?.state.placeholder
                ?? "回执期次，例如 2026-12"
            VStack(alignment: .leading, spacing: 6) {
                if needsManualPeriod {
                    if let invalidPeriod = rawModelPeriod {
                        Text("原提取期次「\(invalidPeriod)」对候选活动无效，请手动填写有效期次。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    TextField(activePlaceholder, text: selection($periods, for: receipt.id))
                    if !item.candidatePeriodKeys.isEmpty {
                        HStack(spacing: 6) {
                            Text("已有期次：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(item.candidatePeriodKeys, id: \.self) { periodKey in
                                Button(periodKey) {
                                    periods[receipt.id] = periodKey
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                if !item.candidateEntitlementIds.isEmpty {
                    Text("同码券不止一张。请核对这条回执对应哪一张，不会新增券。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(item.candidateEntitlementIds, id: \.self) { id in
                        if let detail = store.entitlementDetail(entitlementId: id, contextHoldingId: nil) {
                            let unit = detail.entitlement
                            let cards = store.holdings.filter { unit.linkedHoldingIds.contains($0.id) }
                            let suffixes = cards.compactMap(\.last4).joined(separator: "、")
                            let label = [unit.title, detail.linkedOfferTitle, unit.periodKey, unit.valueDisplay,
                                         suffixes.isEmpty ? nil : "尾号 " + suffixes,
                                         unit.state == .used ? "已使用" : "未使用"].compactMap { $0 }.joined(separator: " · ")
                            Button(label) { confirm(receiptId: receipt.id, choice: .matchVoucher(entitlementId: id)) }
                        }
                    }
                } else if item.conflictsWithSelection {
                    Text("新证据与先前确认的归属不同。已保留原选择，请在活动中核对；忽略本次冲突不会撤销原记录。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !cards.isEmpty {
                    Picker("关联卡片", selection: selection($holdings, for: receipt.id)) {
                        Text("未指定").tag("")
                        ForEach(cards, id: \.id) { card in
                            Text(card.name + " " + (card.last4 ?? "")).tag(card.id)
                        }
                    }
                }
                ForEach(candidateStates) { candidate in
                    let detail = candidate.detail
                    let cycleKey = candidate.cycleKey
                    let state = candidate.state
                    let offerId = detail.id
                    let selectedCycle = cycles[cycleKey]
                    let period = state.effectivePeriod ?? ""
                    let slotKey = receipt.id + ":" + offerId + ":" + period
                    let choices = item.fact.category == .enrollment && !period.isEmpty
                        ? CalendarPlanner.enrollmentSlots(for: detail.offer, period: period) : []
                    if state.needsCycleVerification {
                        Text("活动频率不一定是报名周期，请先核实报名规则。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Picker("\(detail.offer.title) · 核实报名周期", selection: cycleSelection(for: cycleKey)) {
                            Text("请选择真实周期").tag(EnrollmentCycle?.none)
                            ForEach(EnrollmentCycle.allCases, id: \.self) { cycle in
                                Text(Self.cycleLabel(cycle)).tag(EnrollmentCycle?.some(cycle))
                            }
                        }
                    } else if let verified = state.activeCycle, state.needsManualInput {
                        Text("已核实周期：\(Self.cycleLabel(verified))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if choices.count > 1 {
                        Picker("\(detail.offer.title) · 报名场次", selection: selection($slots, for: slotKey)) {
                            Text("选择场次").tag("")
                            ForEach(choices, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Button {
                        let card = holdings[receipt.id].flatMap { $0.isEmpty ? nil : $0 }
                        let slot = slots[slotKey].flatMap { $0.isEmpty ? nil : $0 }
                        confirm(receiptId: receipt.id, choice: .bindOffer(offerId: offerId,
                            period: state.effectivePeriod, holdingID: card, slot: slot, verifiedCycle: selectedCycle))
                    } label: {
                        HStack {
                            Image(systemName: "checkmark.circle")
                            Text("归属：\(detail.offer.title)")
                            Spacer()
                            Text(state.needsCycleVerification && selectedCycle == nil
                                ? "先核实周期"
                                : (state.effectivePeriod ?? "核对期次"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!state.isPeriodValid)
                }
                Button(item.conflictsWithSelection ? "保留原选择，忽略冲突" : "忽略这条回执") {
                    confirm(receiptId: receipt.id, choice: .ignore)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func pendingItemsSection(title: String, items: [PreviewPendingItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))

            ForEach(items) { item in
                Button {
                    switch item.kind {
                    case .trackedDeadline(let offerId):
                        onSelectOffer(offerId)
                    case .expiringEntitlement(let entitlementId):
                        onSelectEntitlement(entitlementId)
                    case .macReceipt:
                        break
                    }
                } label: {
                    QuietCard {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(item.dueDisplay)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func confirm(receiptId: String, choice: ReceiptConfirmationChoice) {
        do {
            try store.confirmReceipt(receiptId: receiptId, choice: choice)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
