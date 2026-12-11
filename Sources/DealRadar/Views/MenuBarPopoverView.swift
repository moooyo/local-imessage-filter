import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: DealStore
    @Environment(\.openWindow) private var openWindow
    @State private var inlineFeedback: String?
    @State private var feedbackTask: Task<Void, Never>?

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
                if store.permissionStatus != .authorized {
                    Button("去授权") {
                        MessagesReaderService.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                } else {
                    Toggle("", isOn: Binding(
                        get: { store.settings.messagesMonitoringEnabled },
                        set: { val in store.updateSettings { $0.messagesMonitoringEnabled = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                Button {
                    activateMainWindow()
                } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("打开主窗口")
            }

            if let progress = store.scanProgress {
                ScanProgressCard(
                    progress: progress,
                    onTogglePause: { store.togglePauseScan() },
                    onCancel: { store.cancelBatchScan() }
                )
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

            if let feedbackText = inlineFeedback ?? store.lastManualPollSummary {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(feedbackText)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if inlineFeedback == nil && store.lastManualPollSummary != nil {
                        Button {
                            store.lastManualPollSummary = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .transition(.opacity)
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
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Button {
                                    store.navigateToDeal(deal)
                                    activateMainWindow()
                                } label: {
                                    HStack(spacing: 6) {
                                        IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 18)
                                        Text(deal.issuerName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        ExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.markDealAsUsed(deal.id)
                                    showFeedback(deal.offerKind == .campaign ? "已标为完成：\(deal.title)" : "已标为已使用：\(deal.title)")
                                } label: {
                                    Image(systemName: "checkmark.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help(deal.offerKind == .campaign ? "标为已完成" : "标为已使用")
                            }

                            HStack(alignment: .center, spacing: 8) {
                                Button {
                                    store.navigateToDeal(deal)
                                    activateMainWindow()
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(deal.title)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if deal.offerKind == .campaign {
                                            Text("\(deal.lifecycle.displayName) · \(deal.progressSummaryText)")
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
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if deal.offerKind == .reward {
                                    if let code = deal.primaryCodeValue, !code.isEmpty {
                                        Button("复制码") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(code, forType: .string)
                                            showFeedback("已复制券码：\(code)")
                                        }
                                        .buttonStyle(.glass)
                                        .controlSize(.mini)
                                        .fixedSize()
                                    } else if let url = deal.primaryLaunchURL {
                                        Button("直达") {
                                            NSWorkspace.shared.open(url)
                                        }
                                        .buttonStyle(.glass)
                                        .controlSize(.mini)
                                        .fixedSize()
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    Task {
                        await store.pollNewMessages(force: true)
                        if store.weChatConfig.hasValidDBKey && !store.weChatConfig.monitoredTargets.isEmpty {
                            await store.pollWeChatIncremental(forceGapLookback: true, notifyUser: true)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if store.isManualPollingNow || store.isWeChatPollingNow || store.scanProgress != nil {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(store.isManualPollingNow || store.isWeChatPollingNow || store.scanProgress != nil ? "扫描中…" : "立即扫描")
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.permissionStatus != .authorized || store.scanProgress != nil || store.isManualPollingNow || store.isWeChatPollingNow)

                Spacer()

                Label(store.activeEngineLabel, systemImage: store.settings.aiEngineMode == .appleOnDevice ? "apple.intelligence" : "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 360)
        .animation(.snappy, value: inlineFeedback)
        .animation(.snappy, value: store.lastManualPollSummary)
        .onDisappear {
            feedbackTask?.cancel()
        }
    }

    private func showFeedback(_ text: String) {
        inlineFeedback = text
        feedbackTask?.cancel()
        feedbackTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            inlineFeedback = nil
        }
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
