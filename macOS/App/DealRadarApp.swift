import AppKit
import DealRadarCore
import DealRadarMacUI
import SwiftUI
import UserNotifications

@MainActor
final class DealRadarNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static weak var attachedStore: WorkspaceStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if NSApp.applicationIconImage == nil, let icon = AppIconMarkView.nsImage {
            NSApp.applicationIconImage = icon
        }
        // Start production listeners (Messages, wx-db, notifications) even when launched hidden
        // (e.g. `open -g -j` or a hidden Login Item) before the main SwiftUI window mounts.
        if let store = Self.attachedStore {
            Task { @MainActor in
                await store.startProductionRuntime()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Self.attachedStore?.runtime?.stop()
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
            Self.attachedStore?.handleNotificationRoute(targetRecordID: targetID)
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
            let productionStore = try WorkspaceStore.production(deferInitialLoad: true)
            DealRadarNotificationDelegate.attachedStore = productionStore
            _store = State(initialValue: productionStore)
        } catch {
            fatalError("Failed to open local Rewards Filter library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup("Rewards Filter", id: WorkspaceWindow.id, for: WorkspaceWindow.self) { _ in
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 760, minHeight: 580)
                .task {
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
        .windowToolbarStyle(.unified(showsTitle: false))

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
