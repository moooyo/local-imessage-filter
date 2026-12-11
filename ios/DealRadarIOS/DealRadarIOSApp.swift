import DealRadarCore
import DealRadarSync
import SwiftUI

@main
struct DealRadarIOSApp: App {
    @State private var store = IOSDealStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .task {
                    await store.onAppActive()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await store.onAppActive() }
                    }
                }
        }
    }
}
