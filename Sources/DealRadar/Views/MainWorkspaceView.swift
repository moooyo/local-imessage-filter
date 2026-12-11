import SwiftUI
import UniformTypeIdentifiers

struct MainWorkspaceView: View {
    @Bindable var store: DealStore
    @State private var isDropOverlayVisible = false

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 260)
        } content: {
            ContentColumnView(store: store)
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 430)
        } detail: {
            DetailColumnView(store: store)
        }
        .navigationSplitViewStyle(.balanced)
        .overlay {
            DropOverlayView(isVisible: isDropOverlayVisible)
        }
        .overlay(alignment: .bottom) {
            ToastOverlayView(store: store)
        }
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

/// Isolated content column switcher so `MainWorkspaceView` never observes `selectedDestination`, `deals`, or banners.
private struct ContentColumnView: View {
    @Bindable var store: DealStore

    var body: some View {
        Group {
            if store.selectedDestination == .mileage {
                MileageListView(store: store)
            } else if store.selectedDestination == .failedLogs {
                ScanLogListView(store: store, failedOnly: true)
            } else if store.selectedDestination == .scanLog {
                ScanLogListView(store: store, failedOnly: false)
            } else {
                DealListView(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Isolated detail column switcher so `store.deals` mutations never invalidate `NavigationSplitView`.
private struct DetailColumnView: View {
    @Bindable var store: DealStore

    var body: some View {
        if store.selectedDestination == .mileage {
            if let account = store.selectedMileageAccount {
                MileageAccountDetailView(store: store, account: account)
                    .id(account.id)
            } else {
                ContentUnavailableView {
                    Label("尚未添加航司里程账户", systemImage: "airplane.circle")
                } description: {
                    Text("一键添加国内三大航 + 吉祥航空，即可通过官网会话抓取、官方短信和 App 截图统一追踪余额与过期明细。")
                } actions: {
                    Button("一键添加三大航 + 吉祥") {
                        store.seedDomesticFourAirlines()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        } else if store.selectedDestination == .scanLog || store.selectedDestination == .failedLogs {
            let sourceLogs = store.selectedDestination == .failedLogs ? store.failedScanLogs : store.scanLogs
            if let logID = store.selectedLogID,
               let entry = sourceLogs.first(where: { $0.id == logID }) ?? store.scanLogs.first(where: { $0.id == logID }) {
                ScanLogDetailView(store: store, entry: entry)
                    .id(entry.id)
            } else {
                ContentUnavailableView(
                    store.selectedDestination == .failedLogs ? "选择一条识别失败记录" : "选择一条扫描记录",
                    systemImage: store.selectedDestination == .failedLogs ? "exclamationmark.triangle" : "doc.text.magnifyingglass",
                    description: Text("查看失败或忽略的详细原因，支持一键重试、换模型重扫或手动捞回。")
                )
            }
        } else if let deal = store.selectedDeal {
            DealDetailView(store: store, deal: deal)
                .id(deal.id)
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
}

/// Inline status banner stack rendered as a normal VStack child inside the content column
/// (never via dynamic `.safeAreaInset` on `NavigationSplitView`).
struct WorkspaceBannerStack: View {
    let store: DealStore

    var body: some View {
        if hasAnyBanner {
            VStack(spacing: 6) {
                if store.permissionStatus != .authorized && !store.isFDABannerDismissed {
                    SystemStatusBanner(
                        tone: .warning,
                        message: "未获得「完全磁盘访问权限」，信息自动监控已暂停，粘贴扫描仍可正常使用。",
                        primaryActionTitle: "打开系统设置",
                        primaryAction: { MessagesReaderService.openFullDiskAccessSettings() },
                        secondaryActionTitle: "重新检测",
                        secondaryAction: { store.refreshSystemStatus() },
                        onDismiss: { store.isFDABannerDismissed = true }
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
                        settingsLinkTitle: "切换引擎",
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
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    private var hasAnyBanner: Bool {
        (store.permissionStatus != .authorized && !store.isFDABannerDismissed)
        || (store.settings.aiEngineMode == .appleOnDevice && !store.appleAIStatus.isAvailable)
        || store.globalErrorBanner != nil
    }
}

private struct DropOverlayView: View {
    let isVisible: Bool

    var body: some View {
        Group {
            if isVisible {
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
        }
        .animation(.smooth, value: isVisible)
    }
}

private struct ToastOverlayView: View {
    let store: DealStore

    var body: some View {
        Group {
            if let toast = store.toast {
                HStack(spacing: 10) {
                    Text(toast.message)
                        .font(.callout.weight(.medium))
                    if toast.showsUndoDelete && store.recentlyDeletedDeal != nil {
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: store.toast)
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
