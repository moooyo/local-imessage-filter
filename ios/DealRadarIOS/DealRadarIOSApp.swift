import DealRadarAI
import DealRadarCore
import DealRadarSync
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class DealRadarIOSAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var store: IOSDealStore? {
        didSet {
            if let store, let deferred = deferredDeepLinkURL {
                deferredDeepLinkURL = nil
                store.pendingDeepLinkURL = deferred
            }
        }
    }
    private var deferredDeepLinkURL: URL?
    private var activeBackgroundPushCount: Int = 0

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        return true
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
        let identifier = response.notification.request.identifier
        guard let url = Self.deepLinkURL(forNotificationIdentifier: identifier) else { return }
        await MainActor.run {
            if let store = self.store {
                store.pendingDeepLinkURL = url
            } else {
                self.deferredDeepLinkURL = url
            }
        }
    }

    nonisolated static func deepLinkURL(forNotificationIdentifier identifier: String) -> URL? {
        if identifier.hasPrefix("deal-expiry-") {
            let rawID = String(identifier.dropFirst("deal-expiry-".count))
            if let uuid = UUID(uuidString: rawID) {
                return URL(string: "dealradar://deal/\(uuid.uuidString)")
            }
        } else if identifier.hasPrefix("deal-new-") {
            let rawID = String(identifier.dropFirst("deal-new-".count))
            if let uuid = UUID(uuidString: rawID) {
                return URL(string: "dealradar://deal/\(uuid.uuidString)")
            }
        } else if identifier.hasPrefix("mileage-expiry-") {
            let remainder = String(identifier.dropFirst("mileage-expiry-".count))
            // Format: mileage-expiry-<36-char-UUID>-30d / -7d
            let candidate = String(remainder.prefix(36))
            if let uuid = UUID(uuidString: candidate) {
                return URL(string: "dealradar://mileage/\(uuid.uuidString)")
            }
            return URL(string: "dealradar://mileage")
        }
        return nil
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
    @State private var store: IOSDealStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let repo: DealRepository
        do {
            let privateDBURL = try DatabaseContainer.defaultDatabaseURL()
            repo = try DealRepository(databaseURL: privateDBURL)
        } catch {
            fatalError("Failed to initialize iOS DealRadar GRDB repository: \(error)")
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
        _store = State(initialValue: IOSDealStore(repository: repo, aiPipeline: pipeline))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .task {
                    appDelegate.store = store
                }
                .onChange(of: scenePhase, initial: true) { _, newPhase in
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
