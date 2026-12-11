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

    public let database: DatabaseService
    public let aiAnalyzer: AIAnalyzerService
    public let notifications: NotificationService
    public let syncCoordinator: CloudKitSyncCoordinator
    public let inboxQueue: SharedInboxQueue?

    private var toastTask: Task<Void, Never>?

    public init() {
        let dbURL = Self.sharedDatabaseURL()
        do {
            self.database = try DatabaseService(databaseURL: dbURL)
        } catch {
            fatalError("Failed to initialize iOS DealRadar database: \(error)")
        }
        self.aiAnalyzer = AIAnalyzerService()
        self.notifications = NotificationService()
        self.syncCoordinator = CloudKitSyncCoordinator(database: self.database)
        self.inboxQueue = try? SharedInboxQueue(appGroupIdentifier: Self.appGroupIdentifier)

        self.syncCoordinator.onStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncStatus = status
                self.refreshPendingOffloadCount()
            }
        }
        self.syncCoordinator.onRemoteDealsApplied = { [weak self] applied in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reloadDeals()
                let leadHours = self.database.loadSettings().expiryReminderLeadTime.rawValue
                for deal in applied {
                    if deal.isDeleted || !deal.isActionable {
                        self.notifications.cancelReminders(for: deal.id)
                    } else {
                        self.notifications.scheduleExpiryReminder(for: deal, leadHours: leadHours)
                    }
                }
            }
        }

        // Restore persisted offload preference, or default to Mac offloading when on-device Apple AI is unavailable.
        if UserDefaults.standard.object(forKey: Self.offloadSettingKey) != nil {
            self.offloadAnalysisToMac = UserDefaults.standard.bool(forKey: Self.offloadSettingKey)
        } else {
            self.offloadAnalysisToMac = !aiAnalyzer.checkAppleAIAvailability().isAvailable
        }

        reloadDeals()
        refreshPendingOffloadCount()
        notifications.requestAuthorizationIfPossible()
        try? syncCoordinator.start()
    }

    public static func sharedDatabaseURL() -> URL {
        if let groupDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return groupDir.appendingPathComponent("dealradar.sqlite")
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("dealradar.sqlite")
    }

    public func reloadDeals() {
        deals = (try? database.loadAllDeals()) ?? []
        refreshPendingOffloadCount()
        refreshWidgetSnapshot()
    }

    public func refreshPendingOffloadCount() {
        pendingMacOffloadCount = syncCoordinator.pendingOutboundInboxTasks().count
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
        await processPendingInboxTasks()
        await syncCoordinator.syncNow()
        refreshPendingOffloadCount()
    }

    /// Handles silent CloudKit APNs pushes in the background so redemptions and Mac-offloaded results sync immediately.
    public func handleRemoteNotification() async -> Bool {
        let beforeCount = deals.count
        let beforeUpdated = deals.map(\.updatedAt).max()
        await syncCoordinator.syncNow()
        reloadDeals()
        let afterUpdated = deals.map(\.updatedAt).max()
        return deals.count != beforeCount || afterUpdated != beforeUpdated
    }

    // MARK: - Filtered Collections & FTS5 Search

    public func pendingRewards(matching query: String = "") -> [DealItem] {
        let base = deals
            .filter(\.isPendingReward)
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
        let base = deals
            .filter(\.isActiveCampaign)
            .sorted { $0.discoveredAt > $1.discoveredAt }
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
        let matchedIDs = database.searchDealIDs(query: trimmed)
        return items.filter { matchedIDs.contains($0.id) }
    }

    public func deal(for id: UUID) -> DealItem? {
        deals.first { $0.id == id }
    }

    // MARK: - Mutations (Synced back to Mac via CloudKit)

    public func markAsUsed(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        deals[idx].lifecycle = deals[idx].offerKind == .campaign ? .campaign(.completed) : .reward(.redeemed)
        deals[idx].lifecycleChangedAt = now
        deals[idx].isRead = true
        deals[idx].userEdited = true
        deals[idx].updatedAt = now
        try? database.upsertDeal(deals[idx])
        notifications.cancelReminders(for: dealID)
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("已标为已使用，双端提醒已取消")
    }

    public func markAsIgnored(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        deals[idx].lifecycle = deals[idx].offerKind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        deals[idx].lifecycleChangedAt = now
        deals[idx].isRead = true
        deals[idx].userEdited = true
        deals[idx].updatedAt = now
        try? database.upsertDeal(deals[idx])
        notifications.cancelReminders(for: dealID)
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("已忽略此优惠")
    }

    public func restoreAsUnused(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        deals[idx].lifecycle = deals[idx].offerKind == .campaign ? .campaign(.inProgress) : .reward(.available)
        deals[idx].lifecycleChangedAt = now
        deals[idx].restoreEpoch += 1
        deals[idx].userEdited = true
        deals[idx].updatedAt = now
        try? database.upsertDeal(deals[idx])
        let leadHours = database.loadSettings().expiryReminderLeadTime.rawValue
        notifications.scheduleExpiryReminder(for: deals[idx], leadHours: leadHours)
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("已恢复为待处理")
    }

    public func deleteDeal(_ dealID: UUID) {
        deals.removeAll { $0.id == dealID }
        try? database.deleteDeal(id: dealID)
        notifications.cancelReminders(for: dealID)
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("已删除并同步")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        let wasDone = deals[idx].isDone
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "ios"
        ).encodedString
        if lifecycle == .awaitingPayout || lifecycle == .completed {
            let target = details.effectiveTarget
            if target > 0 && details.currentValue < target {
                let cp = CampaignProgressEvent.checkpoint(
                    dealID: dealID,
                    periodKey: details.periodKey,
                    authoritativeValue: target,
                    asOf: now,
                    origin: .manualCheckpoint,
                    note: "iPhone 切换至「\(lifecycle.displayName)」",
                    sourceLabel: "iPhone 阶段切换",
                    createdAt: now,
                    hlcTimestamp: hlc
                )
                details.progressEvents.insert(cp, at: 0)
                details.recomputeDerivedProgress()
            }
        }
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(lifecycle)
        deals[idx].lifecycleChangedAt = now
        if wasDone && lifecycle != .completed {
            deals[idx].restoreEpoch += 1
        }
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        if lifecycle == .completed {
            notifications.cancelReminders(for: dealID)
        }
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("阶段已更新为「\(lifecycle.displayName)」")
    }

    public func updateCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        note: String = "",
        sourceLabel: String = "iPhone 更新",
        origin: ProgressEventOrigin = .manualCheckpoint
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let clamped = max(0, currentValue)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "ios"
        ).encodedString
        let checkpoint = CampaignProgressEvent.checkpoint(
            dealID: dealID,
            periodKey: details.periodKey,
            authoritativeValue: clamped,
            asOf: now,
            origin: origin,
            note: note,
            sourceLabel: sourceLabel,
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(checkpoint, at: 0)
        let derived = details.recomputeDerivedProgress()
        let currentLifecycle = deals[idx].campaignLifecycle ?? .inProgress
        let nextLifecycle: CampaignLifecycle = {
            if derived.reachedTarget && (currentLifecycle == .pendingEnrollment || currentLifecycle == .inProgress) {
                return .awaitingPayout
            }
            return CampaignProgressLedger.reconcileCampaignLifecycle(current: currentLifecycle, derived: derived)
        }()
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(nextLifecycle)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("活动进度已同步")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "ios"
        ).encodedString
        let event = CampaignProgressEvent.delta(
            dealID: dealID,
            periodKey: details.periodKey,
            signedDelta: delta,
            effectiveAt: now,
            origin: .manualDelta,
            note: note,
            sourceLabel: "iPhone 记一笔",
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(event, at: 0)
        let derived = details.recomputeDerivedProgress()
        let currentLifecycle = deals[idx].campaignLifecycle ?? .inProgress
        let nextLifecycle = CampaignProgressLedger.reconcileCampaignLifecycle(current: currentLifecycle, derived: derived)
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(nextLifecycle)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("活动进度已同步")
    }

    /// Parses a bank App progress screenshot from Photos on-device or offloads to Mac when enabled.
    public func updateCampaignProgressFromImageData(_ dealID: UUID, imageData: Data) async {
        guard let campaign = deal(for: dealID) else { return }
        let compressed = DealRecordCodec.compressImageData(imageData) ?? imageData
        let dest = database.attachmentsDirectoryURL.appendingPathComponent("ios-progress-\(UUID().uuidString).jpg")
        guard (try? compressed.write(to: dest, options: .atomic)) != nil else {
            showToast("保存截图失败")
            return
        }

        if offloadAnalysisToMac {
            let remoteTask = RemoteInboxTask(
                intent: .updateCampaignProgress,
                targetCampaignID: dealID,
                rawText: "",
                sourceNote: "iPhone 进度截图",
                imageFilePaths: [dest.path],
                state: .pending
            )
            syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            refreshPendingOffloadCount()
            showToast("进度截图已交给 Mac 识别，完成后自动回传")
            await syncCoordinator.syncNow()
            return
        }

        let settings = database.loadSettings()
        do {
            let parsed = try await aiAnalyzer.analyzeProgressUpdate(
                campaign: campaign,
                text: "",
                imageURLs: [dest],
                settings: settings
            )
            let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
            let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
            updateCampaignProgress(dealID, currentValue: value, note: parsed.summaryNote, sourceLabel: "iPhone 截图识别")
        } catch {
            showToast("截图识别失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Imports (Clipboard, Photos & Share Extension)

    public func importFromClipboard() async {
        let text = UIPasteboard.general.string ?? ""
        var imageURLs: [URL] = []
        if let image = UIPasteboard.general.image, let data = image.jpegData(compressionQuality: 0.85) {
            let dest = database.attachmentsDirectoryURL.appendingPathComponent("ios-paste-\(UUID().uuidString).jpg")
            if (try? data.write(to: dest, options: .atomic)) != nil {
                imageURLs.append(dest)
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageURLs.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        await routeImport(text: text, imageURLs: imageURLs, sourceNote: "iPhone 剪贴板")
    }

    public func importFromPhotoData(_ imageData: Data) async {
        let compressed = DealRecordCodec.compressImageData(imageData) ?? imageData
        let dest = database.attachmentsDirectoryURL.appendingPathComponent("ios-photo-\(UUID().uuidString).jpg")
        guard (try? compressed.write(to: dest, options: .atomic)) != nil else {
            showToast("读取图片失败")
            return
        }
        await routeImport(text: "", imageURLs: [dest], sourceNote: "iPhone 相册导入")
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
            syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            refreshPendingOffloadCount()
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

        let settings = database.loadSettings()
        for task in tasks {
            let stagedImages = inboxQueue.imageURLs(for: task)
            let persistedPaths = persistToAttachments(stagedImages)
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
                syncCoordinator.enqueueRemoteInboxTask(remoteTask)
                inboxQueue.markCompleted(task)
                refreshPendingOffloadCount()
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
                    updateCampaignProgress(targetID, currentValue: value, note: parsed.summaryNote, sourceLabel: "分享截图更新")
                }
            }
            inboxQueue.markCompleted(task)
        }
    }

    private func ingestTextAndImages(text: String, imageURLs: [URL], sourceNote: String) async {
        let settings = database.loadSettings()
        let kind: SourceKind = imageURLs.isEmpty ? .manualPaste : .manualImage
        let input = DealAnalysisInput(
            sender: sourceNote,
            text: text,
            imageURLs: imageURLs,
            receivedAt: Date(),
            sourceKind: kind,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: text, from: deals)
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
                if let deal = outcome.dealToPersist {
                    try? database.upsertDeal(deal)
                }
                if let completed = outcome.autoCompletedCampaign {
                    try? database.upsertDeal(completed)
                    if completed.isDone {
                        notifications.cancelReminders(for: completed.id)
                    }
                }
                if let reminder = outcome.dealToScheduleReminder {
                    notifications.scheduleExpiryReminder(for: reminder, leadHours: settings.expiryReminderLeadTime.rawValue)
                }
                if case .inserted = outcome.action {
                    insertedCount += 1
                }
            }
            syncCoordinator.enqueueLocalDirtyDeals()
            refreshWidgetSnapshot()
            showToast(insertedCount > 0 ? "已收录 \(insertedCount) 条优惠并同步" : "已合并到已有优惠")
        } catch {
            showToast("识别失败：\(error.localizedDescription)")
        }
    }

    private func persistToAttachments(_ urls: [URL]) -> [String] {
        var paths: [String] = []
        for url in urls {
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
            let dest = database.attachmentsDirectoryURL.appendingPathComponent("share-\(UUID().uuidString).\(ext)")
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                paths.append(dest.path)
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
