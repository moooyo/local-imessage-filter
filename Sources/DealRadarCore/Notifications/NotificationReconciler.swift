import Foundation
import UserNotifications

public struct PendingNotificationSnapshot: Equatable, Hashable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireDate: Date?
    public let isMustGrab: Bool

    public init(
        identifier: String,
        title: String,
        body: String,
        fireDate: Date?,
        isMustGrab: Bool = false
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.isMustGrab = isMustGrab
    }
}

public protocol NotificationCenterClient: Sendable {
    func pendingRequests() async -> [PendingNotificationSnapshot]
    func removePendingRequests(withIdentifiers identifiers: [String]) async
    func schedule(_ reminder: ScheduledReminder) async throws
}

/// Live `UNUserNotificationCenter` implementation.
/// Embeds typed routing metadata (`eventStableID`, `targetRecordID`, `periodKey`, `occurrenceStateKey`,
/// `airlineLocalDate`, `airlineEventKind`, `governingTimeZoneID`) for direct tap-to-open navigation (C9, R22).
public final class LiveNotificationCenterClient: NotificationCenterClient, @unchecked Sendable {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func pendingRequests() async -> [PendingNotificationSnapshot] {
        let reqs = await center.pendingNotificationRequests()
        return reqs.map { r in
            let fire = (r.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            return PendingNotificationSnapshot(
                identifier: r.identifier,
                title: r.content.title,
                body: r.content.body,
                fireDate: fire,
                isMustGrab: r.content.interruptionLevel == .timeSensitive
            )
        }
    }

    public func removePendingRequests(withIdentifiers identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func schedule(_ reminder: ScheduledReminder) async throws {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        content.userInfo = reminder.routingUserInfo
        content.interruptionLevel = reminder.isMustGrab ? .timeSensitive : .active
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(identifier: reminder.stableID, content: content, trigger: trigger)
        try await center.add(req)
    }
}

public struct NotificationReconcileSummary: Equatable, Sendable {
    public let desiredCount: Int
    public let addedCount: Int
    public let removedCount: Int
    public let unchangedCount: Int

    public init(desiredCount: Int, addedCount: Int, removedCount: Int, unchangedCount: Int) {
        self.desiredCount = desiredCount
        self.addedCount = addedCount
        self.removedCount = removedCount
        self.unchangedCount = unchangedCount
    }
}

/// Stable-ID diff reconciler for scheduled Mac notifications.
/// Runs deterministically on foreground launch and local mutations using a single atomic DB snapshot.
public final class NotificationReconciler: Sendable {
    /// Only the schedulable cases of `ActionEventIdentity.stableID` belong to this reconciler.
    public static let managedPrefixes = [
        "wallet:",
        "wallet_batch:",
        "annual_fee:",
        "repayment:",
        "airline:",
        "occ:",
        "payout:",
    ]

    private func managedRequests() async -> [PendingNotificationSnapshot] {
        await client.pendingRequests().filter { request in
            Self.managedPrefixes.contains { request.identifier.hasPrefix($0) }
        }
    }

    private let walletRepo: WalletRepository
    private let client: any NotificationCenterClient

    public init(
        walletRepository: WalletRepository,
        client: any NotificationCenterClient = LiveNotificationCenterClient()
    ) {
        self.walletRepo = walletRepository
        self.client = client
    }

    @discardableResult
    public func reconcile(
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .current
    ) async throws -> NotificationReconcileSummary {
        let snapshot = try walletRepo.fetchNotificationSnapshot()

        let desired = CalendarPlanner.planReminders(
            offers: snapshot.offers,
            participations: snapshot.participations,
            entitlements: snapshot.entitlements,
            holdings: snapshot.holdings,
            profile: snapshot.profile,
            now: now,
            horizonDays: horizonDays,
            localTimeZone: localTimeZone
        )

        let existingManaged = await managedRequests()
        let existingByID = Dictionary(uniqueKeysWithValues: existingManaged.map { ($0.identifier, $0) })
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.stableID, $0) })

        // Remove stale, completed, skipped, muted, or expired managed reminders
        let toRemove = existingManaged
            .map(\.identifier)
            .filter { desiredByID[$0] == nil }
        if !toRemove.isEmpty {
            await client.removePendingRequests(withIdentifiers: toRemove)
        }

        var added = 0
        var unchanged = 0
        for item in desired {
            if let cur = existingByID[item.stableID],
               cur.title == item.title,
               cur.body == item.body,
               cur.isMustGrab == item.isMustGrab,
               let curFire = cur.fireDate,
               abs(curFire.timeIntervalSince(item.fireDate)) < 60 {
                unchanged += 1
                continue
            }
            try await client.schedule(item)
            added += 1
        }

        return NotificationReconcileSummary(
            desiredCount: desired.count,
            addedCount: added,
            removedCount: toRemove.count,
            unchangedCount: unchanged
        )
    }

    /// Clears all Rewards Filter managed reminders.
    public func clearAllManagedReminders() async {
        let managedIDs = await managedRequests().map(\.identifier)
        await client.removePendingRequests(withIdentifiers: managedIDs)
    }
}
