import DealRadarCore
import SwiftUI

struct CardSpendNoticeDraft {
    static let fields = [
        (label: "每月上限", prompt: "如：每月最多 3,000 分"),
        (label: "适用范围", prompt: "如：指定商户，主附卡合计"),
        (label: "累积规则", prompt: "如：每 1 元积 1 分"),
        (label: "注意事项", prompt: "如：每月需先报名")
    ]
    var lines = Array(repeating: "", count: fields.count)
    var calculation = ""

    var notice: CardSpendNotice? {
        let items = zip(Self.fields, lines).compactMap { field, raw -> CardSpendNotice.Item? in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : .init(label: field.label, text: text)
        }
        guard !items.isEmpty else { return nil }
        let detail = calculation.trimmingCharacters(in: .whitespacesAndNewlines)
        return CardSpendNotice(items: items, calculation: detail.isEmpty ? nil : detail)
    }
}

/// Project only the current card's explicit privileges, never infer limits from a product name or amount.
struct CardSpendNoticeSection: Identifiable {
    let id: String
    let title: String
    let notice: CardSpendNotice

    init?(row: WalletEntitlementRow) {
        let entitlement = row.entitlement
        guard entitlement.family == .standingPrivilege, entitlement.state == .available,
              let notice = entitlement.rewardMetadata.cardSpendNotice, !notice.items.isEmpty else { return nil }
        self.id = row.id
        self.title = entitlement.title
        self.notice = notice
    }
}

extension WalletHoldingGroup {
    var spendNotices: [CardSpendNoticeSection] {
        guard holding?.kind == .card else { return [] }
        return rows.compactMap(CardSpendNoticeSection.init)
    }
}

struct CardSpendNoticeView: View {
    let sections: [CardSpendNoticeSection]
    let onCopied: (String, URL?) -> Void
    @State var isExpanded = false
    @Environment(\.isCompactDetail) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("刷卡提醒", systemImage: "info.circle")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.accent)
                Spacer(minLength: 4)
                if sections.contains(where: { $0.notice.calculation != nil || !$0.notice.references.isEmpty }) {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Text(isExpanded ? "收起" : "查看依据")
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(DRFont.captionStrong)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                    .accessibilityLabel(isExpanded ? "收起折算依据" : "展开折算依据")
                    .accessibilityIdentifier("wallet.card.spendNotice.toggle")
                }
            }

            ForEach(sections) { section in
                if sections.count > 1 {
                    Text(verbatim: section.title)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                }
                ForEach(Array(section.notice.items.enumerated()), id: \.offset) { index, item in
                    noticeRow(number: index + 1, item: item)
                }
                if isExpanded {
                    details(section.notice)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .drElevatedCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wallet.card.spendNotice")
    }

    private func noticeRow(number: Int, item: CardSpendNotice.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: String(number))
                .font(DRFont.captionStrong)
                .foregroundStyle(DRColor.accent)
                .frame(width: 18, height: 18)
                .background(DRColor.tint, in: Circle())
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                                 : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            layout {
                Text(verbatim: item.label)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .fixedSize(horizontal: true, vertical: false)
                Text(verbatim: item.text)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func details(_ notice: CardSpendNotice) -> some View {
        if let calculation = notice.calculation {
            Rectangle().fill(DRColor.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("折算依据")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.ink)
                Text(verbatim: calculation)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        if !notice.references.isEmpty {
            DRFlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(notice.references, id: \.value) { entry in
                    if EntryPresentationMode.classify(entry) == .webURL {
                        EntrySplitActionControl(entry: entry, titleOverride: entry.label, compact: true, onCopied: onCopied)
                    }
                }
            }
        }
    }
}
