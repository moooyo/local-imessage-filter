import SwiftUI

@main
struct DealRadarIOSPreviewApp: App {
    @State private var store = SyntheticWorkspaceStore(capabilities: .iphone)

    var body: some Scene {
        WindowGroup {
            IOSRootView(store: store)
        }
    }
}
