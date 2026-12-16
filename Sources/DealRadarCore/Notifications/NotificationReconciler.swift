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

/// Stable-ID diff reconciler for scheduled notifications (`wallet:`, `airline:`, `occ:`, `payout:`).
/// Runs deterministically on foreground launch, sync commit, and local mutations; enforces iOS 60-request cap.
public final class NotificationReconciler: Sendable {
    public static let managedPrefixes = [
        "wallet:",
        "airline:",
        "occ:",
        "payout:",
    ]

    private let offerRepo: OfferRepository
    private let walletRepo: WalletRepository
    private let client: any NotificationCenterClient

    public init(
        offerRepository: OfferRepository,
        walletRepository: WalletRepository,
        client: any NotificationCenterClient = LiveNotificationCenterClient()
    ) {
        self.offerRepo = offerRepository
        self.walletRepo = walletRepository
        self.client = client
    }

    @discardableResult
    public func reconcile(
        device: ReminderDeviceRole,
        syncEnabled: Bool,
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .current
    ) async throws -> NotificationReconcileSummary {
        let offers = try offerRepo.fetchActiveOffers()
        let participations = try walletRepo.fetchParticipations()
        let entitlements = try walletRepo.fetchActiveEntitlements()
        let holdings = try walletRepo.fetchHoldings(activeOnly: true)
        let profile = try walletRepo.fetchUserProfile()

        let desired = CalendarPlanner.planReminders(
            offers: offers,
            participations: participations,
            entitlements: entitlements,
            holdings: holdings,
            profile: profile,
            device: device,
            syncEnabled: syncEnabled,
            now: now,
            horizonDays: horizonDays,
            localTimeZone: localTimeZone
        )

        let existingAll = await client.pendingRequests()
        let existingManaged = existingAll.filter { snap in
            Self.managedPrefixes.contains { snap.identifier.hasPrefix($0) }
        }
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

    /// Clears all Rewards Filter managed reminders (e.g. when user disables sync on iPhone, E8).
    public func clearAllManagedReminders() async {
        let existing = await client.pendingRequests()
        let managedIDs = existing
            .map(\.identifier)
            .filter { id in Self.managedPrefixes.contains { id.hasPrefix($0) } }
        await client.removePendingRequests(withIdentifiers: managedIDs)
    }
}
