import DealRadarMacUI
import SwiftUI

@main
struct DealRadarMacPreviewApp: App {
    @State private var store = SyntheticWorkspaceStore()
    @State private var ui = PreviewUIActions()

    var body: some Scene {
        WindowGroup("Rewards Filter · Mac 预览") {
            MacRootView(store: store, ui: ui)
                .frame(minWidth: 1020, minHeight: 640)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    ui.openSettings(.operations)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("AI 识别…") {
                    ui.showAIRecognize = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("导入（AI 识别）…") {
                    ui.showAIRecognize = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                ForEach(ManualCreateKind.allCases) { kind in
                    Button(kind.title) {
                        ui.manualCreateKind = kind
                    }
                }
            }

            CommandGroup(replacing: .undoRedo) {
                Button("撤销刚才的操作") {
                    store.undoActiveToastIfAvailable()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(store.activeToast?.undoToken == nil)
            }

            CommandMenu("导航") {
                Button("发现") {
                    store.openSpace(.discovery)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("跟踪") {
                    store.openSpace(.tracking)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("卡包") {
                    store.openSpace(.wallet)
                }
                .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button(store.isGlobalSearch ? "退出全局搜索" : "切换全局搜索") {
                    store.toggleGlobalSearch()
                    if store.isGlobalSearch {
                        ui.focusSearchTrigger += 1
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("已消费信息…") {
                    ui.openSettings(.consumed)
                }

                Button("返回上一页") {
                    store.navigateBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!store.canNavigateBack)
            }
        }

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
