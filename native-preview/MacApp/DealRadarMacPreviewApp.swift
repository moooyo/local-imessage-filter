import DealRadarMacUI
import SwiftUI

@main
struct DealRadarMacPreviewApp: App {
    @State private var store = SyntheticWorkspaceStore()
    @State private var ui = PreviewUIActions()

    var body: some Scene {
        WindowGroup("Rewards Filter · Mac 预览", id: WorkspaceWindow.id, for: WorkspaceWindow.self) { _ in
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 760, minHeight: 580)
        } defaultValue: {
            .main
        }
        .defaultSize(width: 1392, height: 852)
        .commands {
            WorkspaceCommands(store: store, ui: ui)

            CommandMenu("预览") {
                Button("模拟新活动到达", action: store.simulateNewArrival)
                Button("重置示例", action: store.resetSyntheticLibrary)
            }
        }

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
