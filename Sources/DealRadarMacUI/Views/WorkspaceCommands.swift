import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// The same keyboard commands drive the production and seeded preview workspaces.
@MainActor
public struct WorkspaceCommands: Commands {
    private let store: WorkspaceStore
    private let ui: PreviewUIActions
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    public var body: some Commands {
        #if canImport(AppKit)
        CommandGroup(replacing: .appInfo) {
            Button("关于 Rewards Filter") {
                var options: [NSApplication.AboutPanelOptionKey: Any] = [
                    .applicationName: "Rewards Filter",
                    .credits: NSAttributedString(
                        string: "全部数据与本机识别仅保存在这台 Mac。",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 11),
                            .foregroundColor: NSColor.secondaryLabelColor
                        ]
                    )
                ]
                if let icon = AppIconMarkView.nsImage {
                    options[.applicationIcon] = icon
                }
                NSApp.orderFrontStandardAboutPanel(options: options)
            }
        }
        #endif

        CommandGroup(replacing: .newItem) {
            Button("AI 识别…") {
                ui.closeAllModals()
                ui.showAIRecognize = true
            }
            .keyboardShortcut("i", modifiers: .command)

            Button("新建…") {
                ui.closeAllModals()
                switch store.activeSpace {
                case .discovery, .cardApply:
                    ui.manualCreateKind = .offer
                case .tracking:
                    ui.manualCreateKind = .tracking
                case .wallet:
                    ui.manualCreateKind = .card
                case .benefits:
                    ui.manualCreateKind = .entitlement
                }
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
            Button("打开主窗口") {
                openWindow(id: WorkspaceWindow.id, value: WorkspaceWindow.main)
                #if canImport(AppKit)
                NSApp.activate(ignoringOtherApps: true)
                #endif
            }
            .keyboardShortcut("0", modifiers: .command)

            Divider()

            Button("发现") {
                ui.closeAllModals()
                store.openSpace(.discovery)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("开卡礼") {
                ui.closeAllModals()
                store.openSpace(.cardApply)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("跟踪") {
                ui.closeAllModals()
                store.openSpace(.tracking)
            }
            .keyboardShortcut("3", modifiers: .command)

            Button("卡包") {
                ui.closeAllModals()
                store.openSpace(.wallet)
            }
            .keyboardShortcut("4", modifiers: .command)

            Button("权益券") {
                ui.closeAllModals()
                store.openSpace(.benefits)
            }
            .keyboardShortcut("5", modifiers: .command)

            Divider()

            Button("全局搜索") {
                ui.closeAllModals()
                ui.focusSearchTrigger += 1
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("已消费信息…") {
                ui.settingsTab = .consumed
                openSettings()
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
