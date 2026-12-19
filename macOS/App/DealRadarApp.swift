import AppKit
import DealRadarCore
import DealRadarMacUI
import SwiftUI
import UserNotifications

@MainActor
final class DealRadarNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var onRouteNotification: ((String) -> Void)?
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if NSApp.applicationIconImage == nil, let icon = AppIconMarkView.nsImage {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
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
            _store = State(initialValue: try WorkspaceStore.production(deferInitialLoad: true))
        } catch {
            fatalError("Failed to open local Rewards Filter library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup("Rewards Filter", id: WorkspaceWindow.id, for: WorkspaceWindow.self) { _ in
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 760, minHeight: 580)
                .task {
                    appDelegate.onRouteNotification = { targetID in
                        store.handleNotificationRoute(targetRecordID: targetID)
                    }
                    appDelegate.onTerminate = {
                        store.runtime?.stop()
                    }
                    await store.startProductionRuntime()
                }
        } defaultValue: {
            .main
        }
        .defaultSize(width: 1392, height: 852)
        .commands { WorkspaceCommands(store: store, ui: ui) }

        Settings {
            WorkspaceSettingsView(store: store, ui: ui)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))

        MenuBarExtra {
            WorkspaceMenuBarView(store: store, ui: ui)
        } label: {
            let count = store.pendingBadgeCount
            HStack(spacing: 4) {
                Image(systemName: "ticket")
                if count > 0 {
                    Text("\(count)")
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
