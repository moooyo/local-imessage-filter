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
}
