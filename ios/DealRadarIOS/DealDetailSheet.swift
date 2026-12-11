import DealRadarCore
import SwiftUI
import UIKit

struct DealDetailSheet: View {
    @Bindable var store: IOSDealStore
    let deal: DealItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(deal.issuerName) · \(deal.domain.displayName)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(deal.title)
                            .font(.title3.weight(.semibold))
                        if !deal.benefitSummary.isEmpty {
                            Text(deal.benefitSummary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !deal.actionEntries.isEmpty {
                    Section("核销入口") {
                        ForEach(deal.actionEntries) { entry in
                            if let url = entry.launchURL {
                                Button {
                                    openURL(url)
                                } label: {
                                    Label(entry.value, systemImage: "link")
                                }
                            } else if entry.kind == .couponCode || entry.kind == .passphrase {
                                Button {
                                    UIPasteboard.general.string = entry.value
                                    store.showToast("已复制：\(entry.value)")
                                } label: {
                                    Label("\(entry.label)：\(entry.value)", systemImage: "doc.on.doc")
                                }
                            } else if !entry.value.isEmpty {
                                Text(entry.value)
                                    .font(.callout)
                            }

                            if entry.kind == .qrCode,
                               !entry.value.isEmpty,
                               let cgImage = VisionOCRService.generateQRCodeCGImage(from: entry.value, dimension: 220) {
                                HStack {
                                    Spacer()
                                    Image(uiImage: UIImage(cgImage: cgImage))
                                        .interpolation(.none)
                                        .resizable()
                                        .frame(width: 180, height: 180)
                                    Spacer()
                                }
                            }
                        }
                    }
                }

                if !deal.conditions.isEmpty {
                    Section("使用条件") {
                        ForEach(deal.conditions, id: \.self) { cond in
                            Text(cond)
                                .font(.callout)
                        }
                    }
                }

                Section {
                    Button {
                        store.markAsUsed(deal.id)
                        dismiss()
                    } label: {
                        Label("标为已使用 / 已完成", systemImage: "checkmark.circle.fill")
                    }
                    .tint(.green)
                }
            }
            .navigationTitle(deal.offerKind.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
