import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: DealStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusTitle)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { store.settings.messagesMonitoringEnabled },
                    set: { val in store.updateSettings { $0.messagesMonitoringEnabled = val } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

                Button {
                    activateMainWindow()
                } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("打开主窗口")
            }

            VStack(spacing: 8) {
                Button {
                    activateMainWindow()
                    store.openQuickImportFromClipboard()
                } label: {
                    HStack {
                        Image(systemName: "doc.on.clipboard")
                        Text("粘贴剪贴板并扫描")
                        Spacer()
                        Text("⌘⇧V")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)

                Button {
                    activateMainWindow()
                    store.quickImportInitialText = ""
                    store.quickImportInitialImageURLs = []
                    store.showQuickImportSheet = true
                } label: {
                    Label("拖入文本或海报录入", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("近期 / 临期优惠")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if store.menuBarHighlights.isEmpty {
                    Text("暂无待使用优惠，随时粘贴文案或海报试试。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(store.menuBarHighlights) { deal in
                        HStack(spacing: 6) {
                            Button {
                                store.selectedDestination = deal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                                store.selectDeal(deal.id)
                                activateMainWindow()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: deal.offerKind.symbolName)
                                        .font(.caption)
                                        .foregroundStyle(deal.offerKind == .campaign ? Color.accentColor : .secondary)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(deal.issuerName) · \(deal.title)")
                                            .font(.callout)
                                            .lineLimit(1)
                                        if deal.offerKind == .campaign, let c = deal.campaign {
                                            Text("\(c.stage.displayName) · \(c.progressSummaryText)")
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        } else if !deal.benefitSummary.isEmpty {
                                            Text(deal.benefitSummary)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    ExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                                }
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.markDealAsUsed(deal.id)
                            } label: {
                                Image(systemName: "checkmark.circle")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help(deal.offerKind == .campaign ? "标为已完成" : "标为已使用")
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    Task { await store.pollNewMessages() }
                } label: {
                    Label("立即扫描", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.permissionStatus != .authorized)

                Spacer()

                Label(store.activeEngineLabel, systemImage: store.settings.aiEngineMode == .appleOnDevice ? "apple.intelligence" : "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var statusColor: Color {
        if store.permissionStatus != .authorized { return .orange }
        return store.settings.messagesMonitoringEnabled ? .green : .secondary
    }

    private var statusTitle: String {
        if store.permissionStatus != .authorized { return "未授权信息访问" }
        return store.settings.messagesMonitoringEnabled ? "信息监控中" : "监控已暂停"
    }

    private func activateMainWindow() {
        openWindow(id: "main-workspace")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
