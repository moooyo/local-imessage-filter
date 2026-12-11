import DealRadarCore
import DealRadarSync
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lightweight iOS Share Extension (<30MB memory footprint).
/// Never loads an LLM inside the extension process; atomically enqueues text/URL/compressed screenshots
/// into the shared App Group `SharedInboxQueue` for the main App (or Mac) to process.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let appGroupIdentifier = "group.com.dealradar.shared"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let activeCampaigns = loadActiveCampaigns()
        let rootView = ShareExtensionSheetView(
            activeCampaigns: activeCampaigns,
            onSave: { [weak self] intent, targetCampaignID in
                self?.persistSharedItems(intent: intent, targetCampaignID: targetCampaignID)
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: NSError(domain: "DealRadar.Share", code: 0))
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }

    /// Reads lightweight active campaign summaries from the shared read-only JSON snapshot
    /// instead of opening a read-write SQLite connection inside the memory-constrained Share Extension.
    private func loadActiveCampaigns() -> [WidgetSnapshot.ActiveCampaignSummary] {
        guard let url = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier),
              let snapshot = WidgetSnapshotStore.read(from: url) else {
            return []
        }
        return snapshot.activeCampaignSummaries
    }

    private func persistSharedItems(intent: SharedInboxTask.Intent, targetCampaignID: UUID?) {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        Task {
            var collectedTexts: [String] = []
            var collectedImages: [Data] = []

            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   let data = await loadImageData(from: provider) {
                    collectedImages.append(data)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                          let url = await loadURL(from: provider) {
                    collectedTexts.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let str = await loadText(from: provider) {
                    collectedTexts.append(str)
                }
            }

            if let queue = try? SharedInboxQueue(appGroupIdentifier: Self.appGroupIdentifier) {
                _ = try? queue.enqueue(
                    intent: intent,
                    targetCampaignID: targetCampaignID,
                    text: collectedTexts.joined(separator: "\n"),
                    sourceNote: "iOS 系统分享",
                    imageDataList: collectedImages
                )
            }

            await MainActor.run {
                self.extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }

    private func loadImageData(from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                continuation.resume(returning: item as? URL)
            }
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                continuation.resume(returning: item as? String)
            }
        }
    }
}

private struct ShareExtensionSheetView: View {
    let activeCampaigns: [WidgetSnapshot.ActiveCampaignSummary]
    let onSave: (SharedInboxTask.Intent, UUID?) -> Void
    let onCancel: () -> Void

    @State private var selectedIntent: SharedInboxTask.Intent = .importDeal
    @State private var selectedCampaignID: UUID?

    var body: some View {
        NavigationStack {
            Form {
                Picker("处理方式", selection: $selectedIntent) {
                    Text("收入新优惠").tag(SharedInboxTask.Intent.importDeal)
                    Text("更新活动进度").tag(SharedInboxTask.Intent.updateCampaignProgress)
                }
                .pickerStyle(.segmented)

                if selectedIntent == .updateCampaignProgress {
                    if activeCampaigns.isEmpty {
                        Text("当前暂无进行中的活动，将按新优惠收录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("目标活动", selection: $selectedCampaignID) {
                            ForEach(activeCampaigns) { deal in
                                Text("\(deal.issuerName) · \(deal.title)")
                                    .tag(Optional(deal.id))
                            }
                        }
                    }
                }
            }
            .navigationTitle("存入 DealRadar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存入") {
                        let effectiveIntent: SharedInboxTask.Intent = (selectedIntent == .updateCampaignProgress && selectedCampaignID != nil)
                            ? .updateCampaignProgress
                            : .importDeal
                        onSave(effectiveIntent, selectedCampaignID)
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                selectedCampaignID = activeCampaigns.first?.id
            }
        }
    }
}
