import SwiftUI
import UniformTypeIdentifiers

struct MainWorkspaceView: View {
    @Bindable var store: DealStore
    @State private var isDropOverlayVisible = false

    var body: some View {
        ZStack {
            NavigationSplitView {
                SidebarView(store: store)
                    .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 260)
            } content: {
                Group {
                    if store.selectedDestination == .scanLog {
                        ScanLogListView(store: store)
                    } else {
                        DealListView(store: store)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if hasAnyBanner {
                        bannerStack
                    }
                }
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 430)
            } detail: {
                detailPane
            }
            .navigationSplitViewStyle(.balanced)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)

            if isDropOverlayVisible {
                ZStack {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 36))
                            .foregroundStyle(Color.accentColor)
                        Text("松开以扫描优惠")
                            .font(.title3.weight(.semibold))
                        Text("支持促销海报图片或纯文本文件")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 28)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Text(toast)
                            .font(.callout.weight(.medium))
                        if store.recentlyDeletedDeal != nil {
                            Button("撤销") {
                                store.undoDeleteDeal()
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, 18)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: isDropOverlayVisible)
        .animation(.smooth, value: store.toastMessage)
        .onDrop(of: [.fileURL], isTargeted: $isDropOverlayVisible) { providers in
            handleWindowDrop(providers: providers)
        }
        .sheet(isPresented: $store.showQuickImportSheet) {
            QuickImportSheet(store: store)
        }
        .sheet(isPresented: $store.showRescanSheet) {
            RescanSheet(store: store)
        }
        .sheet(isPresented: $store.showOnboardingSheet) {
            OnboardingView(store: store)
        }
    }

    @ViewBuilder
    private var bannerStack: some View {
        VStack(spacing: 6) {
            if store.permissionStatus != .authorized {
                SystemStatusBanner(
                    tone: .warning,
                    message: "未获得「完全磁盘访问权限」，信息自动监控已暂停，粘贴扫描仍可正常使用。",
                    primaryActionTitle: "打开系统设置",
                    primaryAction: { MessagesReaderService.openFullDiskAccessSettings() },
                    secondaryActionTitle: "重新检测",
                    secondaryAction: { store.refreshSystemStatus() },
                    onDismiss: nil
                )
            }

            if store.settings.aiEngineMode == .appleOnDevice,
               case .unavailable(let reason) = store.appleAIStatus {
                SystemStatusBanner(
                    tone: .warning,
                    message: "本机 Apple AI 暂不可用：\(reason)",
                    primaryActionTitle: "重新检测",
                    primaryAction: { store.refreshSystemStatus() },
                    secondaryActionTitle: nil,
                    secondaryAction: nil,
                    onDismiss: nil
                )
            }

            if let errorBanner = store.globalErrorBanner {
                SystemStatusBanner(
                    tone: .error,
                    message: errorBanner,
                    primaryActionTitle: nil,
                    primaryAction: nil,
                    secondaryActionTitle: nil,
                    secondaryAction: nil,
                    onDismiss: { store.globalErrorBanner = nil }
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, hasAnyBanner ? 8 : 0)
        .padding(.bottom, hasAnyBanner ? 4 : 0)
    }

    private var hasAnyBanner: Bool {
        store.permissionStatus != .authorized
        || (store.settings.aiEngineMode == .appleOnDevice && !store.appleAIStatus.isAvailable)
        || store.globalErrorBanner != nil
    }

    @ViewBuilder
    private var detailPane: some View {
        if store.selectedDestination == .scanLog {
            if let logID = store.selectedLogID,
               let entry = store.scanLogs.first(where: { $0.id == logID }) {
                ScanLogDetailView(store: store, entry: entry)
            } else {
                ContentUnavailableView(
                    "选择一条扫描记录",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("查看 AI 忽略或失败的详细原因，支持换模型重扫或一键捞回。")
                )
            }
        } else if let deal = store.selectedDeal {
            DealDetailView(store: store, deal: deal)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "tag")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.quaternary)
                Text("选择左侧优惠查看详情")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleWindowDrop(providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        let collected = DropURLCollector()
        let group = DispatchGroup()

        for provider in validProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collected.append(url)
                }
            }
        }

        group.notify(queue: .main) {
            let urls = collected.snapshot()
            if !urls.isEmpty {
                store.openQuickImportWithDroppedURLs(urls)
            }
        }
        return true
    }
}

private final class DropURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
