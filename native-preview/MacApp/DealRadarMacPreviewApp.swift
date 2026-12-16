import SwiftUI

@main
struct DealRadarMacPreviewApp: App {
    @State private var store = SyntheticWorkspaceStore()

    var body: some Scene {
        WindowGroup("Rewards Filter · Mac 预览") {
            MacRootView(store: store)
                .frame(minWidth: 960, minHeight: 620)
        }
    }
}
