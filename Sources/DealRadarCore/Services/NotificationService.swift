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
        reconcileDealReminders(for: deal, leadHours: leadHours)
    }

    /// Reconciles all AST-derived local reminders for `deal` (expiry, restricted-weekday 09:00 AM,
    /// and unchecked prerequisite enrollment 10:00 AM), cancelling any stale notifications first.
    public func reconcileDealReminders(for deal: DealItem, leadHours: Int, now: Date = Date()) {
        guard isBundledApp else { return }
        cancelReminders(for: deal.id)
        let planned = OfferReminderPlanner.planReminders(
            for: deal,
            expiryLeadHours: leadHours,
            now: now
        )
        guard !planned.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current
        for item in planned {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default

            let trigger: UNNotificationTrigger
            switch item.trigger {
            case .oneShot(let date):
                let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            case .weekly(let foundationWeekday, let hour, let minute):
                var comps = DateComponents()
                comps.weekday = foundationWeekday
                comps.hour = hour
                comps.minute = minute
                trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            }
            center.add(UNNotificationRequest(identifier: item.identifier, content: content, trigger: trigger))
        }
    }

    /// Cancels pending and delivered notifications (expiry, weekday window, enrollment) once a deal is
    /// marked used, ignored, or deleted.
    public func cancelReminders(for dealID: UUID) {
        guard isBundledApp else { return }
        let ids = OfferReminderPlanner.allReminderIdentifiers(for: dealID)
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
