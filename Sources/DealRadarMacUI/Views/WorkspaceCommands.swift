import SwiftUI

/// The same keyboard commands drive the production and seeded preview workspaces.
@MainActor
public struct WorkspaceCommands: Commands {
    private let store: WorkspaceStore
    private let ui: PreviewUIActions

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                ui.openSettings(.operations)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("AI 识别…") {
                ui.closeAllModals()
                ui.showAIRecognize = true
            }
            .keyboardShortcut("i", modifiers: .command)

            Button("新建菜单…") {
                ui.closeAllModals()
                ui.showAddPopover = true
            }
            .keyboardShortcut("n", modifiers: .command)

            Divider()

            ForEach(ManualCreateKind.allCases) { kind in
                Button(kind.title) {
                    ui.closeAllModals()
                    ui.manualCreateKind = kind
                }
            }
        }

        CommandGroup(after: .undoRedo) {
            if store.activeToast?.undoToken != nil {
                Divider()
                Button("撤销刚才的操作") {
                    store.undoActiveToastIfAvailable()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }

        CommandMenu("导航") {
            Button("发现") {
                ui.closeAllModals()
                store.openSpace(.discovery)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("跟踪") {
                ui.closeAllModals()
                store.openSpace(.tracking)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("卡包") {
                ui.closeAllModals()
                store.openSpace(.wallet)
            }
            .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button("全局搜索") {
                ui.closeAllModals()
                store.isGlobalSearch = true
                ui.focusSearchTrigger += 1
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("已消费信息…") {
                ui.openSettings(.consumed)
            }

            if !store.isSyntheticPreview {
                Button("立即扫描本机短信") {
                    Task { await store.triggerLiveMessageScan() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }

            Button("返回上一页") {
                store.navigateBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!store.canNavigateBack)
        }
    }
}
