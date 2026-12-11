import DealRadarCore
import DealRadarSync
import Foundation
import Observation
import UIKit
import WidgetKit

@Observable
@MainActor
public final class IOSDealStore {
    public static let appGroupIdentifier = "group.com.dealradar.shared"
    private static let offloadSettingKey = "com.dealradar.ios.offloadAnalysisToMac"

    public var deals: [DealItem] = []
    public var syncStatus: CloudKitSyncStatus = .idle
    public var isProcessingInbox: Bool = false
    public var pendingMacOffloadCount: Int = 0
    public var offloadAnalysisToMac: Bool = false {
        didSet {
            UserDefaults.standard.set(offloadAnalysisToMac, forKey: Self.offloadSettingKey)
        }
    }
    public var toastMessage: String?

    public let repository: DealRepository
    public let aiAnalyzer: AIAnalyzerService
    public let notifications: NotificationService
    public let syncCoordinator: CloudKitSyncCoordinator
    public let inboxQueue: SharedInboxQueue?

    private var toastTask: Task<Void, Never>?
    private var notificationSubscriberTask: Task<Void, Never>?
    private var widgetSubscriberTask: Task<Void, Never>?
    private var dayChangedObserver: NSObjectProtocol?

    public init(repository: DealRepository? = nil) {
        if let repository {
            self.repository = repository
        } else {
            do {
                // Private app container (`Library/Application Support/DealRadar/dealradar.sqlite`) —
                // NEVER inside `group.com.dealradar.shared`, eliminating iOS `0xdead10cc` terminations.
                let privateDBURL = try DatabaseContainer.defaultDatabaseURL()
                self.repository = try DealRepository(databaseURL: privateDBURL)
            } catch {
                fatalError("Failed to initialize iOS DealRadar GRDB repository: \(error)")
            }
        }
        self.aiAnalyzer = AIAnalyzerService()
        self.notifications = NotificationService()
        self.syncCoordinator = CloudKitSyncCoordinator(repository: self.repository)
        self.inboxQueue = try? SharedInboxQueue(appGroupIdentifier: Self.appGroupIdentifier)

        self.syncCoordinator.onStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncStatus = status
                await self.refreshPendingOffloadCount()
            }
        }
        self.syncCoordinator.onRemoteDealsApplied = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reloadDeals()
            }
        }

        // Attach automatic post-commit subscribers so expiry notifications & WidgetKit snapshots stay in sync.
        self.notificationSubscriberTask = DealRepositorySubscribers.startNotificationSubscriber(
            repository: self.repository,
            notifications: self.notifications
        )
        if let snapshotURL = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier) {
            self.widgetSubscriberTask = DealRepositorySubscribers.startWidgetSnapshotSubscriber(
                repository: self.repository,
                snapshotURL: snapshotURL,
                onSnapshotWritten: {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            )
        }

        self.dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
                await self.reloadDeals()
            }
        }

        // Restore persisted offload preference, or default to Mac offloading when on-device Apple AI is unavailable.
        if UserDefaults.standard.object(forKey: Self.offloadSettingKey) != nil {
            self.offloadAnalysisToMac = UserDefaults.standard.bool(forKey: Self.offloadSettingKey)
        } else {
            self.offloadAnalysisToMac = !aiAnalyzer.checkAppleAIAvailability().isAvailable
        }

        notifications.requestAuthorizationIfPossible()

        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
            await self.reloadDeals()
            try? await self.syncCoordinator.start()
        }
    }

    public func reloadDeals() async {
        deals = (try? await repository.loadAllDeals()) ?? deals
        await refreshPendingOffloadCount()
        refreshWidgetSnapshot()
    }

    public func refreshPendingOffloadCount() async {
        pendingMacOffloadCount = await syncCoordinator.pendingOutboundInboxTasks().count
    }

    /// Atomically writes a lightweight JSON snapshot into the shared App Group container so WidgetKit
    /// and Share Extension render without opening a read-write SQLite connection.
    public func refreshWidgetSnapshot() {
        if let url = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier) {
            let snapshot = WidgetSnapshotStore.buildSnapshot(from: deals)
            try? WidgetSnapshotStore.write(snapshot, to: url)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    public func onAppActive() async {
        _ = try? await repository.rolloverRecurringCampaignsIfNeeded()
        await processPendingInboxTasks()
        await syncCoordinator.syncNow()
        await reloadDeals()
    }

    /// Handles silent CloudKit APNs pushes in the background so redemptions and Mac-offloaded results sync immediately.
    public func handleRemoteNotification() async -> Bool {
        let beforeCount = deals.count
        let beforeUpdated = deals.map(\.updatedAt).max()
        await syncCoordinator.syncNow()
        await reloadDeals()
        let afterUpdated = deals.map(\.updatedAt).max()
        return deals.count != beforeCount || afterUpdated != beforeUpdated
    }

    // MARK: - Filtered Collections & FTS5 Search

    public func pendingRewards(matching query: String = "") -> [DealItem] {
        let now = Date()
        let base = deals
            .filter { $0.isPendingReward(now: now) }
            .sorted { lhs, rhs in
                switch (lhs.expireTime, rhs.expireTime) {
                case let (a?, b?): return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                }
            }
        return filterBySearch(base, query: query)
    }

    public var pendingRewards: [DealItem] {
        pendingRewards(matching: "")
    }

    public func activeCampaigns(matching query: String = "") -> [DealItem] {
        let now = Date()
        let base = deals
            .filter { $0.isActiveCampaign(now: now) }
            .sorted { lhs, rhs in
                if lhs.campaignProgressFraction != rhs.campaignProgressFraction {
                    return lhs.campaignProgressFraction > rhs.campaignProgressFraction
                }
                return lhs.discoveredAt > rhs.discoveredAt
            }
        return filterBySearch(base, query: query)
    }

    public var activeCampaigns: [DealItem] {
        activeCampaigns(matching: "")
    }

    public var archivedDeals: [DealItem] {
        let now = Date()
        return deals
            .filter { $0.isDone || $0.isIgnored || $0.isEffectivelyExpired(now: now) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public var totalRecordedEarningsCNY: Double {
        deals.compactMap { $0.campaign?.totalRecordedEarningsCNY }.reduce(0, +)
    }

    private func filterBySearch(_ items: [DealItem], query: String) -> [DealItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let matchedIDs = repository.searchDealIDsSync(query: trimmed)
        return items.filter { matchedIDs.contains($0.id) }
    }

    public func deal(for id: UUID) -> DealItem? {
        deals.first { $0.id == id }
    }

    private func replaceDealInMemory(_ deal: DealItem, insertIfMissing: Bool = false) {
        if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
            deals[idx] = deal
        } else if insertIfMissing {
            deals.insert(deal, at: 0)
        }
    }

    // MARK: - Mutations (Single Chokepoint via DealRepository -> Auto CloudKit + Widget + Notification Subscribers)

    public func markAsUsed(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deals[idx].offerKind == .campaign ? .campaign(.completed) : .reward(.redeemed)
        deals[idx].lifecycle = target
        deals[idx].isRead = true
        deals[idx].userEdited = true
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(dealID: dealID, to: target) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已标为已使用，双端提醒已取消")
    }

    public func markAsIgnored(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deals[idx].offerKind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        deals[idx].lifecycle = target
        deals[idx].isRead = true
        deals[idx].userEdited = true
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(dealID: dealID, to: target) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已忽略此优惠")
    }

    public func restoreAsUnused(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deals[idx].offerKind == .campaign ? .campaign(.inProgress) : .reward(.available)
        deals[idx].lifecycle = target
        deals[idx].restoreEpoch += 1
        deals[idx].userEdited = true
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(dealID: dealID, to: target, explicitRestore: true) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已恢复为待处理")
    }

    public func deleteDeal(_ dealID: UUID) {
        deals.removeAll { $0.id == dealID }
        Task { [repository] in
            _ = try? await repository.softDeleteDeals(ids: [dealID])
        }
        showToast("已删除并同步")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let wasDone = deals[idx].isDone
        deals[idx].lifecycle = .campaign(lifecycle)
        deals[idx].userEdited = true
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(
                dealID: dealID,
                to: .campaign(lifecycle),
                explicitRestore: wasDone && lifecycle != .completed
            ) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("阶段已更新为「\(lifecycle.displayName)」")
    }

    public func updateCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        note: String = "",
        sourceLabel: String = "iPhone 更新",
        origin: ProgressEventOrigin = .manualCheckpoint
    ) {
        guard deals.contains(where: { $0.id == dealID }) else { return }
        Task { [weak self, repository] in
            if let (persisted, _, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: currentValue,
                asOf: Date(),
                origin: origin,
                note: note,
                sourceLabel: sourceLabel
            ) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("活动进度已同步")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard deals.contains(where: { $0.id == dealID }) else { return }
        Task { [weak self, repository] in
            if let (persisted, _, _) = try? await repository.appendProgressDelta(
                dealID: dealID,
                signedDelta: delta,
                effectiveAt: Date(),
                origin: .manualDelta,
                note: note,
                sourceLabel: "iPhone 记一笔"
            ) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("活动进度已同步")
    }

    /// Parses a bank App progress screenshot from Photos on-device or offloads to Mac when enabled.
    public func updateCampaignProgressFromImageData(_ dealID: UUID, imageData: Data) async {
        guard let campaign = deal(for: dealID) else { return }
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("保存截图失败")
            return
        }

        if offloadAnalysisToMac {
            let remoteTask = RemoteInboxTask(
                intent: .updateCampaignProgress,
                targetCampaignID: dealID,
                rawText: "",
                sourceNote: "iPhone 进度截图",
                imageFilePaths: [stored.fileURL.path],
                state: .pending
            )
            await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            await refreshPendingOffloadCount()
            showToast("进度截图已交给 Mac 识别，完成后自动回传")
            await syncCoordinator.syncNow()
            return
        }

        let settings = await repository.loadSettings()
        do {
            let parsed = try await aiAnalyzer.analyzeProgressUpdate(
                campaign: campaign,
                text: "",
                imageURLs: [stored.fileURL],
                settings: settings
            )
            let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
            let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
            if let (persisted, _, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: value,
                asOf: Date(),
                origin: .screenshotCheckpoint,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: "iPhone 截图识别",
                forceCompleted: parsed.isCompleted
            ) {
                replaceDealInMemory(persisted)
                showToast("活动进度已同步")
            }
        } catch {
            showToast("截图识别失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Imports (Clipboard, Photos & Share Extension)

    public func importFromClipboard() async {
        let text = UIPasteboard.general.string ?? ""
        var imageURLs: [URL] = []
        if let image = UIPasteboard.general.image,
           let data = image.jpegData(compressionQuality: 0.9),
           let stored = try? await repository.attachments.ingestImageData(data) {
            imageURLs.append(stored.fileURL)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageURLs.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        await routeImport(text: text, imageURLs: imageURLs, sourceNote: "iPhone 剪贴板")
    }

    public func importFromPhotoData(_ imageData: Data) async {
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("读取图片失败")
            return
        }
        await routeImport(text: "", imageURLs: [stored.fileURL], sourceNote: "iPhone 相册导入")
    }

    private func routeImport(text: String, imageURLs: [URL], sourceNote: String) async {
        if offloadAnalysisToMac {
            let remoteTask = RemoteInboxTask(
                intent: .importDeal,
                rawText: text,
                sourceNote: sourceNote,
                imageFilePaths: imageURLs.map(\.path),
                state: .pending
            )
            await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            await refreshPendingOffloadCount()
            showToast("已交由 Mac 后台识别，完成后自动回传")
            await syncCoordinator.syncNow()
            return
        }
        await ingestTextAndImages(text: text, imageURLs: imageURLs, sourceNote: sourceNote)
    }

    // MARK: - Share Extension Inbox Consumer

    public func processPendingInboxTasks() async {
        guard let inboxQueue, !isProcessingInbox else { return }
        guard let tasks = try? inboxQueue.pendingTasks(), !tasks.isEmpty else { return }
        isProcessingInbox = true
        defer { isProcessingInbox = false }

        let settings = await repository.loadSettings()
        for task in tasks {
            let stagedImages = inboxQueue.imageURLs(for: task)
            let persistedPaths = await persistToAttachments(stagedImages)
            let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }

            if offloadAnalysisToMac {
                let remoteTask = RemoteInboxTask(
                    id: task.id,
                    createdAt: task.createdAt,
                    intent: task.intent,
                    targetCampaignID: task.targetCampaignID,
                    rawText: task.text,
                    sourceNote: task.sourceNote,
                    imageFilePaths: persistedPaths,
                    state: .pending
                )
                await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
                inboxQueue.markCompleted(task)
                await refreshPendingOffloadCount()
                showToast("已交由 Mac 后台识别，完成后自动回传")
                continue
            }

            switch task.intent {
            case .importDeal:
                await ingestTextAndImages(text: task.text, imageURLs: persistedURLs, sourceNote: task.sourceNote)
            case .updateCampaignProgress:
                if let targetID = task.targetCampaignID,
                   let campaign = deals.first(where: { $0.id == targetID }),
                   let parsed = try? await aiAnalyzer.analyzeProgressUpdate(
                       campaign: campaign,
                       text: task.text,
                       imageURLs: persistedURLs,
                       settings: settings
                   ) {
                    let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
                    let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
                    if let (persisted, _, _) = try? await repository.appendProgressCheckpoint(
                        dealID: targetID,
                        authoritativeValue: value,
                        asOf: Date(),
                        origin: .screenshotCheckpoint,
                        targetOverride: parsed.targetValue,
                        note: parsed.summaryNote,
                        sourceLabel: "分享截图更新",
                        forceCompleted: parsed.isCompleted
                    ) {
                        replaceDealInMemory(persisted)
                    }
                }
            }
            inboxQueue.markCompleted(task)
        }
    }

    private func ingestTextAndImages(text: String, imageURLs: [URL], sourceNote: String) async {
        let settings = await repository.loadSettings()
        let kind: SourceKind = imageURLs.isEmpty ? .manualPaste : .manualImage
        let feedback = (try? await repository.retrieveFeedbackExamples(for: text)) ?? []
        let input = DealAnalysisInput(
            sender: sourceNote,
            text: text,
            imageURLs: imageURLs,
            receivedAt: Date(),
            sourceKind: kind,
            feedbackExamples: feedback
        )
        do {
            let results = try await aiAnalyzer.analyzeMultiple(input: input, settings: settings)
            let valid = results.filter(\.isDeal)
            guard !valid.isEmpty else {
                showToast("未识别为目标机构优惠")
                return
            }
            var insertedCount = 0
            for res in valid {
                let outcome = DealIngestionPipeline.ingest(
                    result: res,
                    input: input,
                    persistedImagePaths: imageURLs.map(\.path),
                    deals: &deals,
                    duplicateHandling: .autoMerge,
                    notifyUser: false
                )
                if let deal = outcome.dealToPersist,
                   let (persisted, _) = try? await repository.upsertLocalDeal(deal, origin: .localIngestion) {
                    replaceDealInMemory(persisted, insertIfMissing: true)
                }
                if let completed = outcome.autoCompletedCampaign,
                   let (persisted, _) = try? await repository.upsertLocalDeal(
                       completed,
                       origin: .localIngestion,
                       preserveExistingLedger: false
                   ) {
                    replaceDealInMemory(persisted)
                }
                if case .inserted = outcome.action {
                    insertedCount += 1
                }
            }
            showToast(insertedCount > 0 ? "已收录 \(insertedCount) 条优惠并同步" : "已合并到已有优惠")
        } catch {
            showToast("识别失败：\(error.localizedDescription)")
        }
    }

    private func persistToAttachments(_ urls: [URL]) async -> [String] {
        var paths: [String] = []
        for url in urls {
            if let data = try? Data(contentsOf: url),
               let stored = try? await repository.attachments.ingestImageData(data) {
                paths.append(stored.fileURL.path)
            }
        }
        return paths
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}
