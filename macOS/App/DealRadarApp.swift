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
                .frame(minWidth: 760, minHeight: 580)
                .task {
                    appDelegate.onRouteNotification = { targetID in
                        store.handleNotificationRoute(targetRecordID: targetID)
                    }
                    await store.startProductionRuntime()
                }
        }
        .defaultSize(width: 1172, height: 798)
        .commands { WorkspaceCommands(store: store, ui: ui) }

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
