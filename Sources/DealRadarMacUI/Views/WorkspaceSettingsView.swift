import AppKit
import SwiftUI

/// Every route into the workspace uses the same scene value to reuse an open window.
public enum WorkspaceWindow: String, Codable, Hashable {
    case main

    public static let id = "workspace"
}

/// Shared content of the system Settings scene in production and preview.
public struct WorkspaceSettingsView: View {
    private let store: WorkspaceStore
    @Bindable private var ui: PreviewUIActions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    public var body: some View {
        SettingsSplitView(
            store: store,
            activeTab: $ui.settingsTab,
            onOpenOffer: { id in
                returnToWorkspace { store.openOffer(id: id, fromTitle: "设置") }
            },
            onOpenEntitlement: { id in
                returnToWorkspace { store.openEntitlement(id: id, fromTitle: "设置") }
            },
            onReauthenticateAirline: { id in
                returnToWorkspace { ui.triggerDetailAction(.reauthenticateAirline(id)) }
            },
            onConnectAirline: { issuer in
                returnToWorkspace { ui.triggerDetailAction(.connectAirline(issuer)) }
            },
            onOpenReprocess: {
                returnToWorkspace { ui.showReprocessSheet = true }
            },
            onOpenOnboarding: {
                returnToWorkspace { ui.showOnboardingSheet = true }
            },
            onOpenAI: {
                returnToWorkspace { ui.showAIRecognize = true }
            },
            onOpenManualCreate: { kind in
                returnToWorkspace { ui.manualCreateKind = kind }
            }
        )
        .overlay(alignment: .bottom) {
            SettingsToastOverlayView(store: store)
        }
    }

    private func returnToWorkspace(_ navigate: () -> Void) {
        ui.closeAllModals()
        navigate()
        openWindow(id: WorkspaceWindow.id, value: WorkspaceWindow.main)
        dismissWindow()
    }
}

private struct SettingsToastOverlayView: View {
    let store: WorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast = store.activeToast {
                TargetedUndoToastView(
                    toast: toast,
                    onUndo: { token in
                        if !store.performUndo(token) {
                            store.showToast("这项操作已无法撤销")
                        }
                    },
                    onDismiss: { store.dismissToast() }
                )
                .padding(.bottom, 12)
                .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.activeToast?.id)
    }
}

/// The MenuBarExtra has its own environment and can route without an open workspace.
public struct WorkspaceMenuBarView: View {
    private let store: WorkspaceStore
    private let ui: PreviewUIActions
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    public var body: some View {
        MenuBarCompanionContentView(
            store: store,
            onOpenAI: {
                openWorkspace { ui.showAIRecognize = true }
            },
            onOpenSettings: { tab in
                ui.settingsTab = tab
                NSApp.activate()
                openSettings()
            },
            onSelectOffer: { id in
                openWorkspace { store.openOffer(id: id, fromTitle: "菜单栏") }
            },
            onSelectTrackedOffer: { id, periodKey, occurrence in
                openWorkspace {
                    store.openTrackedOffer(id: id, fromTitle: "菜单栏", periodKey: periodKey, occurrence: occurrence)
                }
            },
            onSelectEntitlement: { id in
                openWorkspace { store.openEntitlement(id: id, fromTitle: "菜单栏") }
            },
            onSelectHolding: { id in
                openWorkspace { store.openHolding(id: id, fromTitle: "菜单栏") }
            },
            onSelectAirlineValidity: { event in
                openWorkspace {
                    ui.triggerDetailAction(.openAirlineAccount(event.entitlementID, event))
                }
            },
            onOpenPending: {
                openWorkspace { ui.toolbarPanel = .pending }
            },
            onOpenMainWindow: {
                openWorkspace {}
            }
        )
        .frame(width: 380)
    }

    private func openWorkspace(_ navigate: () -> Void) {
        ui.closeAllModals()
        navigate()
        NSApp.activate()
        openWindow(id: WorkspaceWindow.id, value: WorkspaceWindow.main)
    }
}
