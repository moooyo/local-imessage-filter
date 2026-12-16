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
                if projection.totalCount > 0 {
                    SemanticTag("\(projection.totalCount) 项", tone: .accent)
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

    @ViewBuilder
    private func receiptActionButtons(for receipt: SyntheticPendingReceipt) -> some View {
        switch receipt.targetKind {
        case .sharedPoolUsage(let quantity):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(receipt.pendingFact.candidateEntitlementIds, id: \.self) { id in
                    if let pool = store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement {
                        Button("记入\(pool.title)（−\(quantity.formattedString)）") {
                            confirm(receiptId: receipt.id, choice: .applySharedPoolUsage(entitlementId: id))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Button("忽略") {
                    confirm(receiptId: receipt.id, choice: .ignore)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .enrollmentCandidates(let offerIds):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(offerIds, id: \.self) { offerId in
                    if let detail = store.offerDetail(offerId: offerId) {
                        Button {
                            confirm(receiptId: receipt.id, choice: .bindOffer(offerId: offerId))
                        } label: {
                            HStack {
                                Image(systemName: "checkmark.circle")
                                Text("归属：\(detail.offer.title)")
                                Spacer()
                                Text(detail.periodDisplay)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Button("忽略这条回执") {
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
