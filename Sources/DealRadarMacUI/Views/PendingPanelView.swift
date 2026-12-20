import DealRadarCore
import SwiftUI

/// Pending Actions popover (`待办汇总`): native Liquid Glass popover without redundant close chrome (D4A, D6A).
public struct PendingPanelView: View {
    let store: WorkspaceStore
    let onSelectOffer: (String) -> Void
    let onSelectEntitlement: (String) -> Void
    let onSelectHolding: ((String) -> Void)?
    let onSelectTrackedOffer: ((String, String?, OccurrenceIdentity?) -> Void)?
    let onSelectAirlineValidity: ((AirlineEventIdentity) -> Void)?
    let onClose: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeReceiptId: String?
    @State private var errorMessage: String?
    @State private var periods: [String: String] = [:]
    @State private var holdings: [String: String] = [:]
    @State private var slots: [String: String] = [:]
    @State private var cycles: [String: EnrollmentCycle] = [:]

    public init(
        store: WorkspaceStore,
        onSelectOffer: @escaping (String) -> Void,
        onSelectTrackedOffer: ((String, String?, OccurrenceIdentity?) -> Void)? = nil,
        onSelectEntitlement: @escaping (String) -> Void,
        onSelectHolding: ((String) -> Void)? = nil,
        onSelectAirlineValidity: ((AirlineEventIdentity) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.init(
            store: store,
            initialReceiptID: nil,
            onSelectOffer: onSelectOffer,
            onSelectTrackedOffer: onSelectTrackedOffer,
            onSelectEntitlement: onSelectEntitlement,
            onSelectHolding: onSelectHolding,
            onSelectAirlineValidity: onSelectAirlineValidity,
            onClose: onClose
        )
    }

    init(
        store: WorkspaceStore,
        initialReceiptID: String?,
        onSelectOffer: @escaping (String) -> Void,
        onSelectTrackedOffer: ((String, String?, OccurrenceIdentity?) -> Void)? = nil,
        onSelectEntitlement: @escaping (String) -> Void,
        onSelectHolding: ((String) -> Void)? = nil,
        onSelectAirlineValidity: ((AirlineEventIdentity) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.onSelectOffer = onSelectOffer
        self.onSelectTrackedOffer = onSelectTrackedOffer
        self.onSelectEntitlement = onSelectEntitlement
        self.onSelectHolding = onSelectHolding
        self.onSelectAirlineValidity = onSelectAirlineValidity
        self.onClose = onClose
        _activeReceiptId = State(initialValue: initialReceiptID)
    }

    public var body: some View {
        let projection = store.pendingProjection()
        let focusedReceipt = activeReceiptId.flatMap { id in projection.receipts.first(where: { $0.id == id }) }

        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if focusedReceipt != nil {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { activeReceiptId = nil }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help("返回待办汇总")
                    .accessibilityLabel("返回待办汇总")
                    .accessibilityIdentifier("pending.back")
                }

                Text(focusedReceipt != nil ? "核对回执归属" : "待办汇总")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pending.title")

                if focusedReceipt == nil {
                    Text("未来 7 天 · \(projection.badgeCount) 项")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            if let receipt = focusedReceipt {
                ScrollView {
                    receiptReviewPage(receipt)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .clipped()
            } else if projection.isEmpty {
                WorkspaceEmptyStateView(
                    title: "现在没有待办",
                    message: "未来 7 天的临期权益和已跟踪场次会在这里出现。",
                    systemImage: "checkmark.circle"
                )
                .frame(minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if !projection.receipts.isEmpty {
                            let staleCount = store.stalePendingReceiptCount(olderThanDays: 30, in: projection.receipts)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                sectionHeader("待确认 · \(projection.receipts.count)")
                                Spacer()
                                if staleCount > 0 {
                                    Button("忽略 30 天前 (\(staleCount))") {
                                        do {
                                            _ = try store.dismissStalePendingReceipts(olderThanDays: 30)
                                        } catch {
                                            errorMessage = error.localizedDescription
                                        }
                                    }
                                    .buttonStyle(.drCompactNeutral)
                                    .accessibilityIdentifier("pending.dismissStaleReceipts")
                                }
                            }
                            ForEach(projection.receipts) { receipt in
                                inlineReceiptCard(receipt)
                                    .accessibilityIdentifier("pending.receipt.\(receipt.id)")
                            }
                        }

                        if !projection.expiryItems.isEmpty {
                            sectionHeader("临期权益 · \(projection.expiryItems.count)")
                            VStack(spacing: 0) {
                                ForEach(Array(projection.expiryItems.enumerated()), id: \.element.id) { idx, item in
                                    PendingMenuRow(
                                        issuer: item.issuer,
                                        title: item.title,
                                        subtitle: item.subtitle,
                                        trailing: item.dueDisplay,
                                        trailingColor: item.isUrgent ? DRColor.gold : DRColor.dim
                                    ) {
                                        switch item.kind {
                                        case .airlineValidity(let event):
                                            if let onSelectAirlineValidity {
                                                onSelectAirlineValidity(event)
                                            } else {
                                                onSelectEntitlement(event.entitlementID)
                                            }
                                        case .expiringEntitlement(let entId):
                                            onSelectEntitlement(entId)
                                        case .cardAnnualFee(let holdingId, _), .cardRepayment(let holdingId, _):
                                            if let onSelectHolding {
                                                onSelectHolding(holdingId)
                                            } else {
                                                store.openHolding(id: holdingId, fromTitle: "待办汇总")
                                                onClose?()
                                            }
                                        case .trackedDeadline(let offerId):
                                            selectTrackedOffer(offerId, event: item.eventIdentity)
                                        case .macReceipt:
                                            break
                                        }
                                    }
                                    if idx < projection.expiryItems.count - 1 {
                                        Rectangle().fill(DRColor.line).frame(height: 1)
                                    }
                                }
                            }
                            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                        }

                        if !projection.deadlineItems.isEmpty {
                            sectionHeader("报名与开抢 · \(projection.deadlineItems.count)")
                            VStack(spacing: 0) {
                                ForEach(Array(projection.deadlineItems.enumerated()), id: \.element.id) { idx, item in
                                    PendingMenuRow(
                                        issuer: item.issuer,
                                        title: item.title,
                                        subtitle: item.subtitle,
                                        trailing: item.dueDisplay,
                                        trailingColor: item.isUrgent ? DRColor.gold : DRColor.dim
                                    ) {
                                        switch item.kind {
                                        case .trackedDeadline(let offerId):
                                            selectTrackedOffer(offerId, event: item.eventIdentity)
                                        case .expiringEntitlement(let entId):
                                            onSelectEntitlement(entId)
                                        case .cardAnnualFee(let holdingId, _), .cardRepayment(let holdingId, _):
                                            if let onSelectHolding {
                                                onSelectHolding(holdingId)
                                            } else {
                                                store.openHolding(id: holdingId, fromTitle: "待办汇总")
                                                onClose?()
                                            }
                                        case .airlineValidity(let event):
                                            if let onSelectAirlineValidity {
                                                onSelectAirlineValidity(event)
                                            } else {
                                                onSelectEntitlement(event.entitlementID)
                                            }
                                        case .macReceipt:
                                            break
                                        }
                                    }
                                    if idx < projection.deadlineItems.count - 1 {
                                        Rectangle().fill(DRColor.line).frame(height: 1)
                                    }
                                }
                            }
                            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                        }

                        if !projection.progressItems.isEmpty {
                            sectionHeader("进行中")
                            VStack(spacing: 6) {
                                ForEach(projection.progressItems, id: \.identity.stableID) { item in
                                    if let part = store.pendingProgressRoute(for: item.identity),
                                       let offer = store.offerDetail(offerId: part.offerId)?.offer {
                                        let info = store.pendingProgressDisplayInfo(for: item)
                                        PendingProgressCard(
                                            issuer: offer.issuer,
                                            title: info.title,
                                            deadlineText: info.deadlineText,
                                            ratio: info.ratio,
                                            detail: info.detailText
                                        ) {
                                            if let onSelectTrackedOffer { onSelectTrackedOffer(offer.id, part.periodKey, nil) }
                                            else { onSelectOffer(offer.id) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 18)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
            }
        }
        .background(DRColor.sheetBackground)
        .presentationBackground(DRColor.sheetBackground)
        .onKeyPress(.escape) {
            guard activeReceiptId != nil else { return .ignored }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                activeReceiptId = nil
            }
            return .handled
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

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack {
            Text(title)
                .font(DRFont.captionStrong)
                .foregroundStyle(DRColor.dim)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    /// Inline confirmation card matching `Pending.dc.html` with SMS quote + direct action pills.
    private func inlineReceiptCard(_ receipt: SyntheticPendingReceipt) -> some View {
        let poolIds = receipt.pendingFact.candidateEntitlementIds
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: receipt.pendingFact.fact.issuer, size: 26, cornerRadius: 7)
                Text(receipt.headline)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(shortPendingDate(receipt.receivedDisplay))
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }

            Text(receipt.rawExcerpt)
                .font(.system(size: 12.5))
                .foregroundStyle(DRColor.dim)
                .lineLimit(2)
                .lineSpacing(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    colorScheme == .dark ? Color.black.opacity(0.26) : Color.black.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            HStack(spacing: 6) {
                if case .sharedPoolUsage = receipt.targetKind, !poolIds.isEmpty {
                    ForEach(Array(poolIds.prefix(2).enumerated()), id: \.element) { idx, entId in
                        if let title = store.entitlementDetail(entitlementId: entId, contextHoldingId: nil)?.entitlement.title {
                            Button("计入 \(title)") {
                                confirm(receiptId: receipt.id, choice: .applySharedPoolUsage(entitlementId: entId))
                            }
                            .buttonStyle(DRPillButtonStyle(idx == 0 ? .primary : .neutral, compact: true))
                        }
                    }
                    if poolIds.count > 2 {
                        Button("更多…") {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { activeReceiptId = receipt.id }
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                } else {
                    Button("核对归属") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { activeReceiptId = receipt.id }
                    }
                    .buttonStyle(.drCompactPrimary)
                }

                PendingIgnoreButton {
                    confirm(receiptId: receipt.id, choice: .ignore)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DRColor.line, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    private func shortPendingDate(_ raw: String) -> String {
        let prefix = String(raw.prefix(10))
        let parts = prefix.split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)月\(d)日"
        }
        return raw
    }

    private func receiptOverviewSubtitle(_ receipt: SyntheticPendingReceipt) -> String {
        let fact = receipt.pendingFact
        let poolCount = "\(fact.candidateEntitlementIds.count) 个候选权益池"
        switch receipt.targetKind {
        case .campaignCandidates(let offerIds):
            let count = "\(offerIds.count + fact.candidateEntitlementIds.count) 个候选"
            return [count, fact.fact.period].compactMap { $0 }.joined(separator: " · ")
        case .sharedPoolUsage(let quantity):
            return "扣减 \(quantity.formattedString) · \(poolCount)"
        case .sharedPoolBalanceCheckpoint(let balance):
            return "余额 \(balance.formattedString) · \(poolCount)"
        }
    }

    // MARK: - Level 2: Focused Receipt Confirmation Subpage

    private func receiptReviewPage(_ receipt: SyntheticPendingReceipt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: receipt.pendingFact.fact.issuer, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(receipt.headline)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                    Text(shortPendingDate(receipt.receivedDisplay))
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }

            Text(receipt.rawExcerpt)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.ink)
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .textSelection(.enabled)

            receiptActionButtons(for: receipt)
        }
    }

    private struct CandidatePeriodChoice: Identifiable {
        let detail: OfferDetailProjection
        let cycleKey: String
        let state: CalendarPlanner.ReceiptPeriodResolution
        var id: String { detail.id }
    }

    private func selection(_ storage: Binding<[String: String]>, for key: String) -> Binding<String> {
        Binding(get: { storage.wrappedValue[key] ?? "" }, set: { storage.wrappedValue[key] = $0 })
    }

    private static func cycleLabel(_ cycle: EnrollmentCycle) -> String {
        switch cycle {
        case .daily: return "按日报名"
        case .monthly: return "按月报名"
        case .weekly: return "按周报名"
        case .quarterly: return "按季报名"
        case .yearly: return "按年报名"
        case .oneTime: return "仅报名一次"
        }
    }

    private static func periodPlaceholder(for cycle: EnrollmentCycle?) -> String {
        switch cycle {
        case .daily: return "填写日期，如 2026-12-18"
        case .monthly: return "填写期次，如 2026-12"
        case .weekly: return "填写周次，如 2026-W51"
        case .quarterly: return "填写季度，如 2026-Q4"
        case .yearly: return "填写年份，如 2026"
        case .oneTime: return "填写期次，如 2026-12 或 one_time"
        case .none: return "填写期次，如 2026-12"
        }
    }

    private func cycleSelection(for key: String) -> Binding<EnrollmentCycle?> {
        Binding(get: { cycles[key] }, set: { cycles[key] = $0 })
    }

    public static func poolReceiptButtonTitle(poolTitle: String, target: ReceiptTargetKind) -> String {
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
        case .sharedPoolUsage(let quantity):
            poolReceiptChoices(receipt, effect: "扣减 \(quantity.formattedString)")

        case .sharedPoolBalanceCheckpoint(let balance):
            poolReceiptChoices(receipt, effect: "余额更新为 \(balance.formattedString)")

        case .campaignCandidates(let offerIds):
            campaignReceiptChoices(receipt, offerIds: offerIds)
        }
    }

    private func poolReceiptChoices(_ receipt: SyntheticPendingReceipt, effect: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if receipt.pendingFact.candidateEntitlementIds.isEmpty {
                Text("当前暂无符合条件的共享权益池，绑定有效卡片后可刷新候选，或忽略该回执。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            } else {
                Text("请选择这条回执对应的权益池。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                ForEach(receipt.pendingFact.candidateEntitlementIds, id: \.self) { id in
                    if let detail = store.entitlementDetail(entitlementId: id, contextHoldingId: nil) {
                        let pool = detail.entitlement
                        ReceiptChoiceRow(icon: "square.stack", title: pool.title,
                                         subtitle: detail.remainingBalance.map { "当前剩余 \($0.formattedString)" },
                                         trailing: effect) {
                            confirm(receiptId: receipt.id, choice: .applySharedPoolUsage(entitlementId: id))
                        }
                        .accessibilityLabel(Self.poolReceiptButtonTitle(poolTitle: pool.title, target: receipt.targetKind))
                    }
                }
            }

            Button("忽略这条回执") {
                confirm(receiptId: receipt.id, choice: .ignore)
            }
            .buttonStyle(.drCompactNeutral)
            .padding(.top, 4)
        }
    }

    private func campaignReceiptChoices(_ receipt: SyntheticPendingReceipt, offerIds: [String]) -> some View {
        let item = receipt.pendingFact
        let cards = store.candidateCards(for: item)
        let selectedHolding = holdings[receipt.id].flatMap { id in
            cards.contains(where: { $0.id == id }) ? id : nil
        }
        let canBind = !item.conflictsWithSelection && item.candidateEntitlementIds.isEmpty
        let candidateDetails = (canBind ? offerIds : []).compactMap { store.offerDetail(offerId: $0) }
        let candidateStates: [CandidatePeriodChoice] = candidateDetails.map { detail in
            let cycleKey = receipt.id + ":" + detail.id
            let period = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: item.fact.period, manualInput: periods[receipt.id], for: detail.offer,
                category: item.fact.category
            ).effectivePeriod
            let scope = period.map {
                store.receiptScope(offerId: detail.id, periodKey: $0, holdingID: selectedHolding, for: item)
            }
            let hasExistingParticipation = scope?.existing != nil
            let state = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: item.fact.period,
                manualInput: periods[receipt.id],
                for: detail.offer, selectedCycle: hasExistingParticipation ? nil : cycles[cycleKey],
                hasExistingParticipation: hasExistingParticipation,
                category: item.fact.category
            )
            return CandidatePeriodChoice(detail: detail, cycleKey: cycleKey, state: state)
        }
        let needsManualPeriod = candidateStates.contains { $0.state.needsManualInput }
        let invalidModelPeriod: String? = candidateStates.lazy.compactMap { candidate in
            if case .invalid(let raw) = candidate.state.modelStatus { return raw }
            return nil
        }.first
        let activePlaceholder = Self.periodPlaceholder(for: candidateStates.first { $0.state.needsManualInput }?.state.activeCycle)

        return VStack(alignment: .leading, spacing: 8) {
            if needsManualPeriod {
                if let invalidPeriod = invalidModelPeriod {
                    Text("原提取期次「\(invalidPeriod)」对候选活动无效，请手动填写有效期次。")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.gold)
                }
                TextField(activePlaceholder, text: selection($periods, for: receipt.id))
                    .textFieldStyle(.roundedBorder)
                if !item.candidatePeriodKeys.isEmpty {
                    HStack(spacing: 6) {
                        Text("已有期次：")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        ForEach(item.candidatePeriodKeys, id: \.self) { periodKey in
                            Button(periodKey) { periods[receipt.id] = periodKey }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
            if !item.candidateEntitlementIds.isEmpty {
                let hasPlaceholder = item.candidateEntitlementIds.contains { id in
                    store.entitlementDetail(entitlementId: id, contextHoldingId: nil).map { $0.entitlement.credentialCode == nil } == true
                }
                Text(hasPlaceholder ? "补出的券码与已有券相同。若不是同一张，请保留两张。" : "请核对这条回执对应哪张同码券，不会新增券。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                ForEach(item.candidateEntitlementIds, id: \.self) { id in
                    if let detail = store.entitlementDetail(entitlementId: id, contextHoldingId: nil) {
                        let unit = detail.entitlement
                        let cards = store.holdings.filter { unit.linkedHoldingIds.contains($0.id) }
                        let suffixes = cards.compactMap(\.last4).joined(separator: "、")
                        let subtitle = [detail.linkedOfferTitle, unit.periodKey, unit.valueDisplay,
                                        suffixes.isEmpty ? nil : "尾号 " + suffixes,
                                        unit.state == .used ? "已使用" : "未使用"].compactMap { $0 }.joined(separator: " · ")
                        let action = unit.credentialCode == nil ? "独立券，保留两张" : (hasPlaceholder ? "同一张，合并到" : "关联到")
                        ReceiptChoiceRow(icon: "ticket", title: unit.title, subtitle: subtitle, trailing: action) {
                            confirm(receiptId: receipt.id, choice: .matchVoucher(entitlementId: id))
                        }
                    }
                }
            } else if item.conflictsWithSelection {
                Text("新证据与先前确认的归属不同。已保留原选择，请在活动中核对；忽略本次冲突不会撤销原记录。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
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
                let selectedCycle = state.needsCycleVerification ? cycles[cycleKey] : nil
                let period = state.effectivePeriod ?? ""
                let slotKey = receipt.id + ":" + offerId + ":" + period
                let choices = item.fact.category == .enrollment && !period.isEmpty
                    ? CalendarPlanner.enrollmentSlots(for: detail.offer, period: period) : []
                let needsCard = store.receiptScope(offerId: offerId, periodKey: period, holdingID: selectedHolding, for: item).needsCard
                let slot = slots[slotKey].flatMap { choices.contains($0) ? $0 : nil }
                let needsSlot = choices.count > 1 && slot == nil
                if state.needsCycleVerification {
                    Text("活动频率不一定是报名周期，请先核实报名规则。")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.gold)
                    Picker("\(detail.offer.title) · 核实报名周期", selection: cycleSelection(for: cycleKey)) {
                        Text("请选择真实周期").tag(EnrollmentCycle?.none)
                        ForEach(EnrollmentCycle.allCases, id: \.self) { cycle in
                            Text(Self.cycleLabel(cycle)).tag(EnrollmentCycle?.some(cycle))
                        }
                    }
                } else if let verified = state.activeCycle, state.needsManualInput {
                    Text("已核实周期：\(Self.cycleLabel(verified))")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
                if choices.count > 1 {
                    Picker("\(detail.offer.title) · 报名场次", selection: selection($slots, for: slotKey)) {
                        Text("选择场次").tag("")
                        ForEach(choices, id: \.self) { Text($0).tag($0) }
                    }
                }
                let nextStep = if needsCard { "先选卡片" }
                else if state.needsCycleVerification && selectedCycle == nil { "先核实周期" }
                else if needsSlot { "先选场次" }
                else if !state.isValid { "核对期次" }
                else { "确认归属" }
                ReceiptChoiceRow(icon: "calendar.badge.checkmark", title: detail.offer.title,
                                 subtitle: state.effectivePeriod, trailing: nextStep) {
                    confirm(receiptId: receipt.id, choice: .bindOffer(offerId: offerId,
                        period: state.effectivePeriod, holdingID: selectedHolding, slot: slot, verifiedCycle: selectedCycle))
                }
                .disabled(!state.isValid || needsCard || needsSlot)
            }

            Button(item.conflictsWithSelection ? "保留原选择，忽略冲突" : "忽略这条回执") {
                confirm(receiptId: receipt.id, choice: .ignore)
            }
            .buttonStyle(.drCompactNeutral)
            .padding(.top, 4)
        }
    }

    private func selectTrackedOffer(_ offerId: String, event: ActionEventIdentity) {
        if let onSelectTrackedOffer, case .trackedOccurrence(let occurrence) = event {
            onSelectTrackedOffer(offerId, occurrence.periodKey, occurrence)
        } else {
            onSelectOffer(offerId)
        }
    }

    private func confirm(receiptId: String, choice: ReceiptConfirmationChoice) {
        do {
            _ = try store.confirmReceipt(receiptId: receiptId, choice: choice)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                activeReceiptId = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ReceiptChoiceRow: View {
    let icon: String
    let title: String
    let subtitle: String?
    let trailing: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(DRColor.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(DRFont.calloutStrong)
                        .foregroundStyle(DRColor.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Spacer(minLength: 8)
                Text(trailing)
                    .font(DRFont.captionStrong)
                    .foregroundStyle(isEnabled ? DRColor.accent : DRColor.dim)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(isEnabled && isHovered ? DRColor.hover : DRColor.popoverCard,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DRColor.cardBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct PendingProgressCard: View {
    let issuer: String
    let title: String
    let deadlineText: String
    let ratio: Double
    let detail: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: issuer, size: 26, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(title)
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        Spacer()
                        Text(deadlineText)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(DRColor.line).frame(height: 4)
                            let clamped = min(1.0, max(0.0, ratio))
                            if clamped > 0 {
                                Capsule()
                                    .fill(DRColor.solid)
                                    .frame(width: max(4, geo.size.width * clamped), height: 4)
                            }
                        }
                    }
                    .frame(height: 4)
                    Text(detail)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isHovered ? DRColor.hover : DRColor.popoverCard,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct PendingIgnoreButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button("忽略", action: action)
            .font(DRFont.footnote)
            .foregroundStyle(isHovered ? DRColor.ink : DRColor.dim)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
    }
}

private struct PendingMenuRow: View {
    let issuer: String
    let title: String
    let subtitle: String
    let trailing: String
    let trailingColor: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: issuer.isEmpty ? "other" : issuer, size: 26, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                Spacer(minLength: 6)
                Text(trailing)
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(trailingColor)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isHovered ? DRColor.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
