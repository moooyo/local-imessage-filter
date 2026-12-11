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

    public var deals: [DealItem] = []
    public var syncStatus: CloudKitSyncStatus = .idle
    public var isProcessingInbox: Bool = false
    public var offloadAnalysisToMac: Bool = false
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
                self?.syncStatus = status
            }
        }
        self.syncCoordinator.onRemoteDealsApplied = { [weak self] applied in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reloadDeals()
                for deal in applied where deal.isDeleted || deal.status != .unused || deal.isDone {
                    self.notifications.cancelReminders(for: deal.id)
                }
            }
        }

        reloadDeals()
        // Default to offloading AI to Mac if this iPhone does not support on-device Apple Intelligence.
        self.offloadAnalysisToMac = !aiAnalyzer.checkAppleAIAvailability().isAvailable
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
        refreshWidgetSnapshot()
    }

    /// Atomically writes a lightweight JSON snapshot into the shared App Group container so WidgetKit
    /// never opens a read-write SQLite connection under its strict memory limit.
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

    // MARK: - Filtered Collections

    public var pendingRewards: [DealItem] {
        deals
            .filter(\.isPendingReward)
            .sorted { lhs, rhs in
                switch (lhs.expireTime, rhs.expireTime) {
                case let (a?, b?): return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                }
            }
    }

    public var activeCampaigns: [DealItem] {
        deals
            .filter(\.isActiveCampaign)
            .sorted { $0.discoveredAt > $1.discoveredAt }
    }

    public var totalRecordedEarningsCNY: Double {
        deals.compactMap { $0.campaign?.totalRecordedEarningsCNY }.reduce(0, +)
    }

    // MARK: - Mutations (Synced back to Mac via CloudKit)

    public func markAsUsed(_ dealID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        deals[idx].status = .used
        deals[idx].isRead = true
        deals[idx].userEdited = true
        if deals[idx].offerKind == .campaign {
            deals[idx].campaign?.stage = .completed
        }
        try? database.upsertDeal(deals[idx])
        notifications.cancelReminders(for: dealID)
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("已标为已使用，双端提醒已取消")
    }

    public func updateCampaignProgress(_ dealID: UUID, currentValue: Double, note: String = "") {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let clamped = max(0, currentValue)
        let delta = clamped - details.currentValue
        details.currentValue = clamped
        details.progressHistory.insert(
            ProgressEntry(valueAfter: clamped, delta: delta != 0 ? delta : nil, note: note, sourceLabel: "iPhone 更新"),
            at: 0
        )
        let target = details.effectiveTarget
        if target > 0 && clamped >= target && (details.stage == .pendingEnrollment || details.stage == .inProgress) {
            details.stage = .awaitingPayout
        }
        deals[idx].campaign = details
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        syncCoordinator.enqueueLocalDirtyDeals()
        refreshWidgetSnapshot()
        showToast("活动进度已同步")
    }

    public func importFromClipboard() async {
        let text = UIPasteboard.general.string ?? ""
        var imageURLs: [URL] = []
        if let image = UIPasteboard.general.image, let data = image.jpegData(compressionQuality: 0.85) {
            let dest = database.attachmentsDirectoryURL.appendingPathComponent("ios-paste-\(UUID().uuidString).jpg")
            if (try? data.write(to: dest)) != nil {
                imageURLs.append(dest)
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageURLs.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        await ingestTextAndImages(text: text, imageURLs: imageURLs, sourceNote: "iPhone 剪贴板")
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
                    updateCampaignProgress(targetID, currentValue: value, note: parsed.summaryNote)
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
                    if completed.status == .used {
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
