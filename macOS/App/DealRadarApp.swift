import AppKit
import DealRadarCore
import DealRadarMacUI
import SwiftUI
import UserNotifications

@MainActor
final class DealRadarNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var onRouteNotification: ((String) -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let targetID = response.notification.request.content.userInfo["targetRecordID"] as? String
        guard let targetID, !targetID.isEmpty else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            self.onRouteNotification?(targetID)
        }
    }
}

@main
struct DealRadarApp: App {
    @NSApplicationDelegateAdaptor(DealRadarNotificationDelegate.self) private var appDelegate
    @State private var store: WorkspaceStore
    @State private var ui = PreviewUIActions()

    init() {
        do {
            _store = State(initialValue: try WorkspaceStore.production())
        } catch {
            fatalError("Failed to open local Rewards Filter library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup("Rewards Filter") {
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 1020, minHeight: 640)
                .task {
                    appDelegate.onRouteNotification = { targetID in
                        store.handleNotificationRoute(targetRecordID: targetID)
                    }
                    await store.startProductionRuntime()
                }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    ui.openSettings(.operations)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("AI 识别…") {
                    ui.showAIRecognize = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("导入（AI 识别）…") {
                    ui.showAIRecognize = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                ForEach(ManualCreateKind.allCases) { kind in
                    Button(kind.title) {
                        ui.manualCreateKind = kind
                    }
                }
            }

            CommandGroup(replacing: .undoRedo) {
                Button("撤销刚才的操作") {
                    store.undoActiveToastIfAvailable()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(store.activeToast?.undoToken == nil)
            }

            CommandMenu("导航") {
                Button("发现") {
                    store.openSpace(.discovery)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("跟踪") {
                    store.openSpace(.tracking)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("卡包") {
                    store.openSpace(.wallet)
                }
                .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button(store.isGlobalSearch ? "退出全局搜索" : "切换全局搜索") {
                    store.toggleGlobalSearch()
                    if store.isGlobalSearch {
                        ui.focusSearchTrigger += 1
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("已消费信息…") {
                    ui.openSettings(.consumed)
                }

                Button("立即扫描本机短信") {
                    Task { await store.triggerLiveMessageScan() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("返回上一页") {
                    store.navigateBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!store.canNavigateBack)
            }
        }

        MenuBarExtra {
            MenuBarCompanionContentView(
                store: store,
                onOpenAI: {
                    NSApp.activate(ignoringOtherApps: true)
                    ui.showAIRecognize = true
                },
                onOpenSettings: { tab in
                    NSApp.activate(ignoringOtherApps: true)
                    ui.openSettings(tab)
                },
                onSelectOffer: { id in
                    NSApp.activate(ignoringOtherApps: true)
                    store.openOffer(id: id, fromTitle: "菜单栏")
                },
                onSelectEntitlement: { id in
                    NSApp.activate(ignoringOtherApps: true)
                    store.openEntitlement(id: id, fromTitle: "菜单栏")
                }
            )
            .frame(width: 340)
        } label: {
            let count = store.pendingBadgeCount
            Label(count > 0 ? "\(count)" : "", systemImage: "sparkles")
        }
        .menuBarExtraStyle(.window)
    }
}
