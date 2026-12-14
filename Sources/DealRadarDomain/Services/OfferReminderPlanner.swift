import Foundation

/// Pure, platform-agnostic notification plan derived from a `DealItem` and its structured `OfferRuleSpec` AST.
public struct PlannedDealReminder: Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case expiry
        case weekdayWindow
        case enrollmentPrerequisite
    }

    public enum Trigger: Equatable, Hashable, Sendable {
        case oneShot(Date)
        /// Repeating local calendar trigger (`foundationWeekday`: `1` = Sunday ... `7` = Saturday).
        case weekly(foundationWeekday: Int, hour: Int, minute: Int)
    }

    public let identifier: String
    public let kind: Kind
    public let title: String
    public let body: String
    public let trigger: Trigger

    public init(
        identifier: String,
        kind: Kind,
        title: String,
        body: String,
        trigger: Trigger
    ) {
        self.identifier = identifier
        self.kind = kind
        self.title = title
        self.body = body
        self.trigger = trigger
    }
}

/// Pure Foundation planner deriving expiry, restricted-weekday, and unchecked-enrollment reminders
/// from a `DealItem` and its `OfferRuleSpec` AST (zero `UserNotifications` dependency for 100% testability).
public enum OfferReminderPlanner {
    /// All deterministic notification identifiers that may exist for a given `dealID`.
    public static func allReminderIdentifiers(for dealID: UUID) -> [String] {
        let id = dealID.uuidString
        var ids = [
            "deal-new-\(id)",
            "deal-expiry-\(id)",
            "deal-enroll-\(id)"
        ]
        for isoDay in 1...7 {
            ids.append("deal-weekday-\(id)-\(isoDay)")
        }
        return ids
    }

    /// Computes all active local notifications that should be scheduled for `deal` at `now`.
    public static func planReminders(
        for deal: DealItem,
        expiryLeadHours: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlannedDealReminder] {
        guard !deal.isDeleted, deal.isActionable, !deal.isEffectivelyExpired(now: now) else {
            return []
        }

        var reminders: [PlannedDealReminder] = []
        let id = deal.id.uuidString
        let spec = deal.effectiveRuleSpec

        // 1. Standard expiry reminder
        if expiryLeadHours > 0, let expireTime = deal.expireTime {
            let triggerDate = expireTime.addingTimeInterval(-Double(expiryLeadHours) * 3600)
            if triggerDate > now {
                reminders.append(PlannedDealReminder(
                    identifier: "deal-expiry-\(id)",
                    kind: .expiry,
                    title: "优惠即将过期 · \(deal.issuerName)",
                    body: "\(deal.title) 将在 \(expiryLeadHours) 小时后截止",
                    trigger: .oneShot(triggerDate)
                ))
            }
        }

        // 2. AST weekday-window reminder (e.g. Friday-only or weekend-only recurring offers;
        //    capped at <= 3 days/week so daily offers never spam).
        let restrictedWeekdays: Set<Int> = {
            var days = Set<Int>()
            for pred in spec.eligibility.flattenedPredicates {
                if case .timeWindow(let window) = pred {
                    days.formUnion(window.weekdays)
                }
            }
            return days
        }()
        if !restrictedWeekdays.isEmpty && restrictedWeekdays.count <= 3 {
            let summary = deal.benefitSummary.isEmpty ? deal.title : "\(deal.title)（\(deal.benefitSummary)）"
            for isoDay in restrictedWeekdays.sorted() where (1...7).contains(isoDay) {
                let foundationWeekday = (isoDay == 7) ? 1 : (isoDay + 1)
                reminders.append(PlannedDealReminder(
                    identifier: "deal-weekday-\(id)-\(isoDay)",
                    kind: .weekdayWindow,
                    title: "今日活动日 · \(deal.issuerName)",
                    body: "\(summary)，别忘了参与",
                    trigger: .weekly(foundationWeekday: foundationWeekday, hour: 9, minute: 0)
                ))
            }
        }

        // 3. AST prerequisite enrollment reminder (fires at next 10:00 AM >= 2h from `now`, strictly before expiry;
        //    automatically disappears once the user checks off `enrollmentCompleted = true`).
        if spec.requiresEnrollment && !deal.enrollmentCompleted {
            if let fireDate = nextMorningEnrollmentDate(after: now, expireTime: deal.expireTime, calendar: calendar) {
                let channelHint = spec.enrollmentChannel.map { "在「\($0)」" } ?? ""
                reminders.append(PlannedDealReminder(
                    identifier: "deal-enroll-\(id)",
                    kind: .enrollmentPrerequisite,
                    title: "别忘先报名 · \(deal.issuerName)",
                    body: "「\(deal.title)」需先\(channelHint)报名，完成后可在详情页勾选",
                    trigger: .oneShot(fireDate)
                ))
            }
        }

        return reminders
    }

    private static func nextMorningEnrollmentDate(
        after now: Date,
        expireTime: Date?,
        calendar: Calendar
    ) -> Date? {
        let minTrigger = now.addingTimeInterval(2 * 3600)
        var target = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: now) ?? minTrigger
        if target < minTrigger {
            target = calendar.date(byAdding: .day, value: 1, to: target) ?? minTrigger
        }
        if let expireTime, target >= expireTime {
            // If expiring before next 10:00 AM, nudge 2h from now if still >= 1h before deadline.
            let urgent = now.addingTimeInterval(2 * 3600)
            if urgent < expireTime.addingTimeInterval(-3600) {
                return urgent
            }
            return nil
        }
        return target
    }
}
