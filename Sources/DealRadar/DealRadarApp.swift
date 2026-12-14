import AppKit
import DealRadarAI
@_exported import DealRadarCore
@_exported import DealRadarMacIngestion
import SwiftUI

@main
struct DealRadarApp: App {
    @State private var store: DealStore

    init() {
        // Ensure standard macOS app activation when launched directly via SwiftPM or .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        let repo: DealRepository
        do {
            repo = try DealRepository()
        } catch {
            fatalError("Failed to initialize DealRadar GRDB repository: \(error)")
        }
        let pipeline = OfferIntelligenceEngine(
            executionConfig: AIExecutionConfig(
                apiKeyResolver: CloudAPIKeyResolver.makeKeychainAwareResolver(),
                onCascadeDisagreement: { record in
                    Task {
                        try? await repo.recordCascadeDisagreement(record)
                    }
                }
            )
        )
        _store = State(initialValue: DealStore(repository: repo, aiPipeline: pipeline))
    }

    var body: some Scene {
        WindowGroup("Rewards Filter", id: "main-workspace") {
            MainWorkspaceView(store: store)
                .frame(minWidth: 980, minHeight: 640)
                .task {
                    if CommandLine.arguments.contains("--retry-failed"), store.scanProgress == nil {
                        store.retryAllFailedLogs()
                    } else if CommandLine.arguments.contains("--scan-all"), store.scanProgress == nil {
                        store.startManualRescan(from: .distantPast, to: Date(), mode: .unscannedAndFailed)
                    } else if CommandLine.arguments.contains("--scan-1y"), store.scanProgress == nil {
                        let now = Date()
                        let start = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
                        store.startManualRescan(from: start, to: now, mode: .unscannedAndFailed)
                    }
                }
        }
        .defaultSize(width: 1180, height: 740)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                let isScanBusy = store.scanProgress != nil || store.isManualPollingNow || store.isWeChatPollingNow
                let isDealSelectionInactive = store.selectedDestination == .mileage
                    || store.selectedDestination == .scanLog
                    || store.selectedDestination == .failedLogs
                    || store.selectedDeal == nil

                Button("粘贴并扫描录入") {
                    store.openQuickImportFromClipboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Button(isScanBusy ? "正在扫描新信息…" : "立即扫描新信息") {
                    Task {
                        await store.pollNewMessages(force: true)
                        if store.weChatConfig.hasValidDBKey && !store.weChatConfig.monitoredTargets.isEmpty {
                            await store.pollWeChatIncremental(forceGapLookback: true, notifyUser: true)
                        }
                    }
                }
                .disabled(store.permissionStatus != .authorized || isScanBusy)

                Button(store.scanProgress != nil ? "正在重新扫描信息…" : "手动重新扫描信息…") {
                    store.showRescanSheet = true
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(store.scanProgress != nil)

                Button("扫描最近 1 年全部信息") {
                    let now = Date()
                    let start = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
                    store.startManualRescan(from: start, to: now, mode: .unscannedAndFailed)
                }
                .disabled(store.permissionStatus != .authorized || store.scanProgress != nil)

                Button("扫描全部历史信息") {
                    store.startManualRescan(from: .distantPast, to: Date(), mode: .unscannedAndFailed)
                }
                .disabled(store.permissionStatus != .authorized || store.scanProgress != nil)

                Divider()

                Button(toggleDealDoneTitle) {
                    if let deal = store.selectedDeal {
                        if deal.isDone {
                            store.restoreDealToActive(deal.id)
                        } else {
                            store.markDealAsUsed(deal.id)
                        }
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(isDealSelectionInactive)

                Button("忽略此优惠") {
                    if let deal = store.selectedDeal, !deal.isIgnored {
                        store.markDealAsIgnored(deal.id)
                    }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(isDealSelectionInactive || store.selectedDeal?.isIgnored == true)

                Divider()

                Button("查看首次引导…") {
                    store.showOnboardingSheet = true
                }
            }

            CommandMenu("视图") {
                Button("待领奖励") { store.selectedDestination = .pendingRewards }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("进行中活动") { store.selectedDestination = .activeCampaigns }
                    .keyboardShortcut("2", modifiers: [.command])
                Button("即将过期") { store.selectedDestination = .expiringSoon }
                    .keyboardShortcut("3", modifiers: [.command])
                Button("已完成 / 已使用") { store.selectedDestination = .completed }
                    .keyboardShortcut("4", modifiers: [.command])
                Button("全部优惠") { store.selectedDestination = .allDeals }
                    .keyboardShortcut("5", modifiers: [.command])
                Button("航司里程") { store.selectedDestination = .mileage }
                    .keyboardShortcut("6", modifiers: [.command])
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(store: store)
        } label: {
            MenuBarIconView(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }

    private var toggleDealDoneTitle: String {
        guard let deal = store.selectedDeal else {
            return "标为已使用 / 已完成"
        }
        if deal.isDone {
            return "恢复为进行中"
        }
        return deal.offerKind == .campaign ? "标为已完成" : "标为已使用"
    }
}

/// Isolated menu bar icon observer so `scanProgress` ticks never trigger `App.body` / `WindowGroup` re-evaluation.
private struct MenuBarIconView: View {
    let store: DealStore

    var body: some View {
        Image(systemName: symbolName)
            .accessibilityLabel("Rewards Filter")
    }

    private var symbolName: String {
        if store.scanProgress != nil {
            return "tag.circle.fill"
        }
        if store.permissionStatus != .authorized || store.globalErrorBanner != nil {
            return "exclamationmark.circle"
        }
        return "tag"
    }
}
