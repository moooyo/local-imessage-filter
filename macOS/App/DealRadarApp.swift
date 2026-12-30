import AppKit
import DealRadarCore
import DealRadarMacUI
import SwiftUI
import UserNotifications

@MainActor
final class DealRadarNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static weak var attachedStore: WorkspaceStore?
    private var businessDayTimer: Timer?

    // The app can stay in the menu bar for months, including while the Mac sleeps or travels across time zones.
    @objc private func refreshBusinessDay(_ sender: Any? = nil) {
        businessDayTimer?.invalidate()
        let now = Date()
        let localTZ = TimeZone.autoupdatingCurrent
        let nextLocalMidnight = CalendarPlanner.civilDate(of: now, in: localTZ)
            .addingDays(1)
            .date(in: localTZ.identifier, hour: 0)
        let nextShanghaiMidnight = ISO8601Timestamp.civilDate(from: now)
            .addingDays(1)
            .date(in: "Asia/Shanghai", hour: 0)
        if let earliestMidnight = [nextLocalMidnight, nextShanghaiMidnight].compactMap({ $0 }).min() {
            let timer = Timer(fireAt: earliestMidnight, interval: 0, target: self,
                              selector: #selector(refreshBusinessDay), userInfo: nil, repeats: false)
            RunLoop.main.add(timer, forMode: .common)
            businessDayTimer = timer
        }
        Self.attachedStore?.refreshCalendarDayIfNeeded()
    }

    @objc private func handleSystemDidWake(_ notification: Notification) {
        Self.attachedStore?.runtime?.notifySystemDidWake()
        refreshBusinessDay()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleSystemDidWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBusinessDay),
                                               name: .NSSystemClockDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBusinessDay),
                                               name: .NSSystemTimeZoneDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBusinessDay),
                                               name: .NSCalendarDayChanged, object: nil)
        refreshBusinessDay()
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

    func applicationDidBecomeActive(_ notification: Notification) {
        Self.attachedStore?.refreshCalendarDayIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        businessDayTimer?.invalidate()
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
