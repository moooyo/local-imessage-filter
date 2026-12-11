import DealRadarCore
import DealRadarSync
import SwiftUI
import UIKit

@MainActor
final class DealRadarIOSAppDelegate: NSObject, UIApplicationDelegate {
    weak var store: IOSDealStore?
    private var activeBackgroundPushCount: Int = 0

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let store else {
            completionHandler(.noData)
            return
        }
        activeBackgroundPushCount += 1
        DatabaseContainer.postResumeNotification()
        Task { @MainActor in
            let changed = await store.handleRemoteNotification()
            activeBackgroundPushCount = max(0, activeBackgroundPushCount - 1)
            // Only re-suspend GRDB once ALL overlapping background pushes have finished,
            // and suspend strictly BEFORE invoking `completionHandler`.
            if activeBackgroundPushCount == 0 && application.applicationState == .background {
                DatabaseContainer.postSuspendNotification()
            }
            completionHandler(changed ? .newData : .noData)
        }
    }
}

@main
struct DealRadarIOSApp: App {
    @UIApplicationDelegateAdaptor(DealRadarIOSAppDelegate.self) private var appDelegate
    @State private var store = IOSDealStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .task {
                    appDelegate.store = store
                    await store.onAppActive()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        DatabaseContainer.postResumeNotification()
                        Task { await store.onAppActive() }
                    case .background:
                        DatabaseContainer.postSuspendNotification()
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
