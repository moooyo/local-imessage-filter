import Foundation
import UserNotifications

public final class NotificationService: Sendable {
    private var isBundledApp: Bool {
        #if os(iOS)
        return true
        #else
        return Bundle.main.bundleURL.pathExtension == "app"
        #endif
    }

    public init() {}

    public func requestAuthorizationIfPossible() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func notifyNewDeal(_ deal: DealItem) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = "发现新优惠 · \(deal.issuerName)"
        content.body = deal.benefitSummary.isEmpty ? deal.title : "\(deal.title)（\(deal.benefitSummary)）"
        content.sound = .default

        let request = UNNotificationRequest(identifier: "deal-new-\(deal.id.uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    public func scheduleExpiryReminder(for deal: DealItem, leadHours: Int) {
        guard isBundledApp, deal.isActionable, !deal.isEffectivelyExpired(), leadHours > 0, let expireTime = deal.expireTime else { return }
        let triggerDate = expireTime.addingTimeInterval(-Double(leadHours) * 3600)
        guard triggerDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "优惠即将过期 · \(deal.issuerName)"
        content.body = "\(deal.title) 将在 \(leadHours) 小时后截止"
        content.sound = .default

        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: triggerDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: "deal-expiry-\(deal.id.uuidString)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    /// Cancels pending and delivered notifications once a deal is marked used or ignored.
    public func cancelReminders(for dealID: UUID) {
        guard isBundledApp else { return }
        let ids = ["deal-new-\(dealID.uuidString)", "deal-expiry-\(dealID.uuidString)"]
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Cancels scheduled mileage expiry notifications for a deleted or reset mileage account.
    public func cancelMileageExpiryReminders(for accountID: UUID) {
        guard isBundledApp else { return }
        let baseID = "mileage-expiry-\(accountID.uuidString)"
        let ids = ["\(baseID)-30d", "\(baseID)-7d"]
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Schedules 30-day and 7-day local notifications for the next upcoming expiry batch of an airline mileage account.
    public func reconcileMileageExpiryReminders(for account: MileageAccount, now: Date = Date()) {
        guard isBundledApp else { return }
        cancelMileageExpiryReminders(for: account.id)
        let center = UNUserNotificationCenter.current()
        let baseID = "mileage-expiry-\(account.id.uuidString)"

        guard !account.isDeleted, let nextBatch = account.nextExpiryBatch(now: now), nextBatch.milesAmount > 0 else {
            return
        }
        let amountStr = account.formattedBalance(nextBatch.milesAmount)
        let expiryStr = nextBatch.expireDate.formatted(date: .abbreviated, time: .omitted)

        for leadDays in [30, 7] {
            let triggerDate = nextBatch.expireDate.addingTimeInterval(-Double(leadDays) * 86_400)
            guard triggerDate > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = "航司里程即将过期 · \(account.issuerName)"
            content.body = account.expiryPolicy == .rollingActivity
                ? "\(account.programName) \(amountStr) 将于 \(expiryStr) 过期，任意变动即可顺延 \(account.expiryMonths) 个月"
                : "\(account.programName) 有 \(amountStr) 将于 \(expiryStr) 过期（剩余 \(leadDays) 天）"
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: triggerDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: "\(baseID)-\(leadDays)d", content: content, trigger: trigger))
        }
    }
}
