import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: DealStore
    @Environment(\.openWindow) private var openWindow
    @State private var inlineFeedback: String?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var hoveredDealID: UUID?

    private var isWeChatMonitoringActive: Bool {
        store.permissionStatus == .authorized
            && store.weChatConfig.monitoringEnabled
            && store.weChatConfig.hasValidDBKey
            && !store.weChatConfig.monitoredTargets.isEmpty
    }

    private var isWeChatConfigured: Bool {
        store.weChatConfig.hasValidDBKey && !store.weChatConfig.monitoredTargets.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(statusTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    if store.permissionStatus != .authorized {
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                Button("去授权") {
                                    MessagesReaderService.openFullDiskAccessSettings()
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.small)

                                Button {
                                    activateMainWindow()
                                } label: {
                                    Image(systemName: "macwindow")
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                                .help("打开主窗口")
                                .accessibilityLabel("打开主窗口")
                            }
                        }
                    } else {
                        Toggle("", isOn: Binding(
                            get: { store.settings.messagesMonitoringEnabled },
                            set: { val in store.updateSettings { $0.messagesMonitoringEnabled = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help(store.settings.messagesMonitoringEnabled ? "暂停「信息」自动监控" : "启用「信息」自动监控")
                        .accessibilityLabel("信息自动监控开关")

                        GlassEffectContainer {
                            Button {
                                activateMainWindow()
                            } label: {
                                Image(systemName: "macwindow")
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .help("打开主窗口")
                            .accessibilityLabel("打开主窗口")
                        }
                    }
                }

                if store.permissionStatus == .authorized {
                    HStack(spacing: 8) {
                        sourceStatusPill(
                            symbol: "message.fill",
                            title: store.settings.messagesMonitoringEnabled ? "信息 · 监控中" : "信息 · 已暂停",
                            isActive: store.settings.messagesMonitoringEnabled
                        )
                        sourceStatusPill(
                            symbol: "ellipsis.message.fill",
                            title: weChatStatusLabel,
                            isActive: isWeChatMonitoringActive
                        )
                    }
                    .monospacedDigit()
                }
            }

            if let progress = store.scanProgress {
                ScanProgressCard(
                    progress: progress,
                    onTogglePause: { store.togglePauseScan() },
                    onCancel: { store.cancelBatchScan() }
                )
            }

            GlassEffectContainer(spacing: 8) {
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
                                .opacity(0.8)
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
                        .help("关闭提示")
                        .accessibilityLabel("关闭扫描提示")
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
                HStack(spacing: 6) {
                    Text(store.sortOrder == .newest ? "最新发现" : "即将过期优先")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !store.menuBarHighlights.isEmpty {
                        Text("\(store.menuBarHighlights.count) 条")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button {
                        store.sortOrder = store.sortOrder == .newest ? .expiringSoon : .newest
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 9, weight: .semibold))
                            Text(store.sortOrder == .newest ? "切换临期" : "切换最新")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("在「最新发现优先」与「即将过期优先」间切换")
                }

                if store.menuBarHighlights.isEmpty {
                    Text("暂无待使用优惠，随时粘贴文案或海报试试。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(store.menuBarHighlights) { deal in
                                highlightRow(deal)
                            }
                        }
                    }
                    .frame(maxHeight: 280)
                }
            }

            Divider()

            HStack {
                GlassEffectContainer {
                    Button {
                        Task {
                            await store.pollNewMessages(force: true)
                            if isWeChatConfigured {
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
                }

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: engineIconName)
                        .font(.caption)
                        .foregroundStyle(engineIconColor)
                    Text(store.activeEngineLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help(store.activeEngineLabel)
            }
        }
        .padding(14)
        .frame(width: 360)
        .animation(.snappy, value: inlineFeedback)
        .animation(.snappy, value: store.lastManualPollSummary)
        .onDisappear {
            feedbackTask?.cancel()
            hoveredDealID = nil
        }
    }

    private func sourceStatusPill(symbol: String, title: String, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption2)
                .foregroundStyle(isActive ? .green : .secondary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            (isActive ? Color.green : Color.secondary).opacity(0.10),
            in: Capsule()
        )
    }

    private var weChatStatusLabel: String {
        if isWeChatMonitoringActive {
            return "微信 · \(store.weChatConfig.monitoredTargets.count) 个会话"
        }
        if isWeChatConfigured {
            return "微信 · 已暂停"
        }
        return "微信 · 未配置"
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
        return (store.settings.messagesMonitoringEnabled || isWeChatMonitoringActive) ? .green : .secondary
    }

    private var statusTitle: String {
        if store.permissionStatus != .authorized { return "未授权信息访问" }
        switch (store.settings.messagesMonitoringEnabled, isWeChatMonitoringActive) {
        case (true, true): return "信息与微信监控中"
        case (true, false): return "信息监控中"
        case (false, true): return "微信监控中"
        case (false, false): return "监控已暂停"
        }
    }

    private var engineIconName: String {
        switch store.settings.aiEngineMode {
        case .appleOnDevice: return "apple.intelligence"
        case .applePCC: return "lock.icloud"
        case .cloudAPI:
            return store.settings.isLocalOrLANEndpoint ? "lock.shield.fill" : "cloud"
        }
    }

    private var engineIconColor: Color {
        if store.settings.aiEngineMode == .cloudAPI && store.settings.isLocalOrLANEndpoint {
            return .green
        }
        return .secondary
    }

    @ViewBuilder
    private func highlightRow(_ deal: DealSummaryRow) -> some View {
        let isHovered = hoveredDealID == deal.id
        HStack(alignment: .center, spacing: 8) {
            Button {
                store.navigateToDeal(deal)
                activateMainWindow()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if !deal.isRead {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                        }
                        IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 18)
                        Text(deal.issuerName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        ExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                    }

                    Text(deal.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .trailing, spacing: 6) {
                Button {
                    store.markDealAsUsed(deal.id)
                    showFeedback(deal.offerKind == .campaign ? "已标为完成：\(deal.title)" : "已标为已使用：\(deal.title)")
                } label: {
                    Image(systemName: "checkmark.circle")
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(deal.offerKind == .campaign ? "标为已完成" : "标为已使用")
                .accessibilityLabel(deal.offerKind == .campaign ? "标为已完成" : "标为已使用")

                if let code = deal.primaryCodeValue, !code.isEmpty {
                    Button("复制码") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        showFeedback("已复制券码：\(code)")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .fixedSize()
                } else if let url = deal.primaryLaunchURL {
                    Button("直达") {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .fixedSize()
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            Color.primary.opacity(isHovered ? 0.065 : 0.03),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hovering in
            hoveredDealID = hovering ? deal.id : (hoveredDealID == deal.id ? nil : hoveredDealID)
        }
        .contextMenu {
            if let code = deal.primaryCodeValue, !code.isEmpty {
                Button("复制券码", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    showFeedback("已复制券码：\(code)")
                }
            }
            if let url = deal.primaryLaunchURL {
                Button("打开链接", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("在主窗口查看", systemImage: "macwindow") {
                store.navigateToDeal(deal)
                activateMainWindow()
            }
            Divider()
            Button(
                deal.offerKind == .campaign ? "标为已完成" : "标为已使用",
                systemImage: "checkmark.circle.fill"
            ) {
                store.markDealAsUsed(deal.id)
                showFeedback(deal.offerKind == .campaign ? "已标为完成：\(deal.title)" : "已标为已使用：\(deal.title)")
            }
            Button("忽略", systemImage: "eye.slash") {
                store.markDealAsIgnored(deal.id)
                showFeedback("已忽略：\(deal.title)")
            }
        }
    }

    private func activateMainWindow() {
        openWindow(id: "main-workspace")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
