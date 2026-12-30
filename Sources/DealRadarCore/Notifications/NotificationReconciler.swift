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
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .autoupdatingCurrent
        let comps = cal.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: reminder.fireDate)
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
/// Serializes overlapping runs end-to-end (non-reentrant across awaits) so stale snapshots can never
/// resurrect muted/completed/deleted reminders, and prioritizes high-stakes reminders within the OS 64-request budget.
public actor NotificationReconciler {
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

    /// `UNUserNotificationCenter` enforces a 64 pending local notification ceiling per app.
    public static let maxScheduledNotifications = 64

    private let walletRepo: WalletRepository
    private let client: any NotificationCenterClient
    private var isReconciling = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        walletRepository: WalletRepository,
        client: any NotificationCenterClient = LiveNotificationCenterClient()
    ) {
        self.walletRepo = walletRepository
        self.client = client
    }

    private func acquireSerialSlot() async {
        if !isReconciling {
            isReconciling = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSerialSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isReconciling = false
        }
    }

    private func managedRequests() async -> [PendingNotificationSnapshot] {
        await client.pendingRequests().filter { request in
            Self.managedPrefixes.contains { request.identifier.hasPrefix($0) }
        }
    }

    private static func priorityTier(for reminder: ScheduledReminder, now: Date) -> Int {
        if reminder.isMustGrab { return 0 }
        let id = reminder.stableID
        let isFinancialOrObligation = id.hasPrefix("repayment:")
            || id.hasPrefix("annual_fee:")
            || id.hasPrefix("airline:")
            || id.hasPrefix("payout:")
        if isFinancialOrObligation || reminder.fireDate <= now.addingTimeInterval(48 * 3600) {
            return 1
        }
        return 2
    }

    private static func selectWithinBudget(
        _ reminders: [ScheduledReminder],
        now: Date,
        limit: Int
    ) -> [ScheduledReminder] {
        let cap = max(1, limit)
        var seen = Set<String>()
        let unique = reminders.filter { seen.insert($0.stableID).inserted }
        guard unique.count > cap else { return unique }
        let prioritized = unique.sorted { lhs, rhs in
            let lt = priorityTier(for: lhs, now: now)
            let rt = priorityTier(for: rhs, now: now)
            if lt != rt { return lt < rt }
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.stableID < rhs.stableID
        }
        return Array(prioritized.prefix(cap)).sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.stableID < rhs.stableID
        }
    }

    @discardableResult
    public func reconcile(
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .autoupdatingCurrent,
        maxScheduledCount: Int = NotificationReconciler.maxScheduledNotifications
    ) async throws -> NotificationReconcileSummary {
        await acquireSerialSlot()
        defer { releaseSerialSlot() }

        let snapshot = try walletRepo.fetchNotificationSnapshot()

        let planned = CalendarPlanner.planReminders(
            offers: snapshot.offers,
            participations: snapshot.participations,
            entitlements: snapshot.entitlements,
            holdings: snapshot.holdings,
            profile: snapshot.profile,
            now: now,
            horizonDays: horizonDays,
            localTimeZone: localTimeZone
        )
        let desired = Self.selectWithinBudget(planned, now: now, limit: maxScheduledCount)

        let existingManaged = await managedRequests()
        let existingByID = Dictionary(existingManaged.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let desiredByID = Dictionary(desired.map { ($0.stableID, $0) }, uniquingKeysWith: { first, _ in first })

        // Remove stale, completed, skipped, muted, evicted, or expired managed reminders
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
        await acquireSerialSlot()
        defer { releaseSerialSlot() }
        let managedIDs = await managedRequests().map(\.identifier)
        await client.removePendingRequests(withIdentifiers: managedIDs)
    }
}
