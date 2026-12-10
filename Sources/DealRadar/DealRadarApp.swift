import AppKit
import SwiftUI

@main
struct DealRadarApp: App {
    @State private var store = DealStore()

    init() {
        // Ensure standard macOS app activation when launched directly via SwiftPM or .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("DealRadar", id: "main-workspace") {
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
                Button("粘贴并扫描录入") {
                    store.openQuickImportFromClipboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("手动重新扫描信息…") {
                    store.showRescanSheet = true
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button("扫描最近 1 年全部信息") {
                    let now = Date()
                    let start = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
                    store.startManualRescan(from: start, to: now, mode: .unscannedAndFailed)
                }

                Button("扫描全部历史信息") {
                    store.startManualRescan(from: .distantPast, to: Date(), mode: .unscannedAndFailed)
                }

                Divider()

                Button("查看首次引导…") {
                    store.showOnboardingSheet = true
                }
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
}

/// Isolated menu bar icon observer so `scanProgress` ticks never trigger `App.body` / `WindowGroup` re-evaluation.
private struct MenuBarIconView: View {
    let store: DealStore

    var body: some View {
        Image(systemName: symbolName)
            .accessibilityLabel("DealRadar")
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
