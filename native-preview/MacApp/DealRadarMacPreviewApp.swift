import DealRadarMacUI
import SwiftUI

@main
struct DealRadarMacPreviewApp: App {
    @State private var store = SyntheticWorkspaceStore()
    @State private var ui = PreviewUIActions()

    var body: some Scene {
        WindowGroup("Rewards Filter · Mac 预览") {
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 760, minHeight: 580)
        }
        .defaultSize(width: 1172, height: 798)
        .commands { WorkspaceCommands(store: store, ui: ui) }

        MenuBarExtra {
            MenuBarCompanionContentView(
                store: store,
                onOpenAI: { ui.showAIRecognize = true },
                onOpenSettings: { tab in ui.openSettings(tab) },
                onSelectOffer: { id in store.openOffer(id: id, fromTitle: "菜单栏") },
                onSelectEntitlement: { id in store.openEntitlement(id: id, fromTitle: "菜单栏") }
            )
            .frame(width: 340)
        } label: {
            let count = store.pendingBadgeCount
            Label(count > 0 ? "\(count)" : "", systemImage: "sparkles")
        }
        .menuBarExtraStyle(.window)
    }
}
