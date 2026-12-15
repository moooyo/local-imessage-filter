import Foundation

public enum ReminderDeviceRole: String, Sendable {
    case mac
    case iphone
}

public enum ReminderTriggerKind: String, Codable, Hashable, Sendable {
    case walletExpiry = "wallet_expiry"
    case trackedDeadline = "tracked_deadline"
    case timedDrop = "timed_drop"
}

public struct ScheduledReminder: Equatable, Hashable, Sendable {
    public let stableID: String          // "\(slotID):\(offsetLabel)"
    public let kind: ReminderTriggerKind
    public let targetRecordID: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let isMustGrab: Bool

    public init(
        stableID: String,
        kind: ReminderTriggerKind,
        targetRecordID: String,
        title: String,
        body: String,
        fireDate: Date,
        isMustGrab: Bool = false
    ) {
        self.stableID = stableID
        self.kind = kind
        self.targetRecordID = targetRecordID
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.isMustGrab = isMustGrab
    }
}

/// Pragmatic 3-trigger notification occurrence planner:
/// 1. Wallet expiry (automatic, Q1): 7 days + 1 day before dated vouchers, claim deadlines & airline expiry batches.
/// 2. Tracked offer signup / deadline (opt-in on Track): 1 day + 1 hour before.
/// 3. Timed drop (opt-in on Track): 10 minutes before opening; `must_grab` dual-schedules on both devices (Q2).
public enum CalendarPlanner {
    public static let iosRequestCap = 60

    public static func planReminders(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        profile: UserProfileRecord,
        device: ReminderDeviceRole,
        syncEnabled: Bool,
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .current
    ) -> [ScheduledReminder] {
        let horizonEnd = now.addingTimeInterval(TimeInterval(horizonDays) * 86_400)
        var reminders: [ScheduledReminder] = []

        let isPrimary = shouldScheduleNormalOn(
            device: device,
            setting: profile.primaryReminderDevice,
            syncEnabled: syncEnabled
        )

        // MARK: Trigger 1 — Automatic Wallet Expiry (7d + 1d, Q1)
        if isPrimary {
            var seenEntitlementIDs = Set<String>()
            for ent in entitlements {
                guard seenEntitlementIDs.insert(ent.id).inserted else { continue }
                guard ent.deletedAt == nil, !ent.muted else { continue }
                guard ent.state == .available || ent.state == .claimable else { continue }
                if let bal = BalanceCalculator.remainingBalance(from: ent.logs), bal.minorUnits <= 0 {
                    continue
                }

                // Direct expires_at on entitlement
                if let expStr = ent.expiresAt, let targetDate = parseDeadlineDate(expStr, timeZone: localTimeZone) {
                    reminders.append(contentsOf: makeLeadReminders(
                        slotID: "wallet:\(ent.id)",
                        kind: .walletExpiry,
                        targetRecordID: ent.id,
                        title: "\(ent.issuer) · \(ent.title)",
                        bodyPrefix: ent.state == .claimable ? "待领取权益即将截止" : "卡包权益即将到期",
                        deadline: targetDate,
                        leads: [("7d", 7 * 86_400), ("1d", 86_400)],
                        isMustGrab: false,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    ))
                }

                // Airline official expiry batches (buckets_json)
                for (idx, bucket) in ent.buckets.enumerated() {
                    guard bucket.quantity.minorUnits > 0, let expDate = bucket.expiresAt,
                          let targetDate = expDate.date(in: localTimeZone.identifier, hour: 10, minute: 0) else {
                        continue
                    }
                    reminders.append(contentsOf: makeLeadReminders(
                        slotID: "bucket:\(ent.id):\(idx)",
                        kind: .walletExpiry,
                        targetRecordID: ent.id,
                        title: "\(ent.issuer) · \(bucket.label)",
                        bodyPrefix: "\(bucket.quantity.formattedString)即将到期",
                        deadline: targetDate,
                        leads: [("7d", 7 * 86_400), ("1d", 86_400)],
                        isMustGrab: false,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    ))
                }
            }
        }

        // MARK: Triggers 2 & 3 — Opt-in Tracked Offer Deadlines & Timed Drops
        let offerByID = Dictionary(uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) })

        for part in participations {
            guard part.trackingEnabled, part.reminderLevel != .off else { continue }
            guard part.enrollmentState != .skipped && part.enrollmentState != .stopped else { continue }
            guard let offer = offerByID[part.offerId] else { continue }

            let isMustGrab = (part.reminderLevel == .mustGrab)
            // Q2: must_grab schedules redundantly on BOTH devices; others follow primary device (C8).
            guard isMustGrab || isPrimary else { continue }

            let planning = offer.planningRules

            // Trigger 2: Tracked signup / campaign deadline (1d + 1h before)
            if part.enrollmentState != .enrolled,
               let deadlineStr = planning?.enrollmentDeadline ?? offer.deadline,
               deadlineStr != "长期",
               let targetDate = parseDeadlineDate(deadlineStr, timeZone: localTimeZone) {
                reminders.append(contentsOf: makeLeadReminders(
                    slotID: "track:\(part.id)",
                    kind: .trackedDeadline,
                    targetRecordID: offer.id,
                    title: "\(offer.issuer) · \(offer.title)",
                    bodyPrefix: "活动报名/截止提醒",
                    deadline: targetDate,
                    leads: [("1d", 86_400), ("1h", 3_600)],
                    isMustGrab: isMustGrab,
                    profile: profile,
                    now: now,
                    horizonEnd: horizonEnd,
                    localTimeZone: localTimeZone
                ))
            }

            // Trigger 3: Opt-in timed drop (10m before opening)
            if let drop = planning?.dropSchedule {
                let openings = expandDropOpenings(drop, from: now, to: horizonEnd)
                for opening in openings {
                    let fireDate = opening.addingTimeInterval(-600) // 10 minutes before
                    guard fireDate > now && fireDate <= horizonEnd else { continue }
                    let adjusted = adjustForQuietHours(
                        fireDate: fireDate,
                        deadline: opening,
                        isMustGrab: isMustGrab,
                        profile: profile,
                        localTimeZone: localTimeZone
                    )
                    guard let finalFire = adjusted, finalFire > now && finalFire < opening else { continue }
                    let slotStamp = Int64(opening.timeIntervalSince1970)
                    reminders.append(
                        ScheduledReminder(
                            stableID: "drop:\(part.id):\(slotStamp):10m",
                            kind: .timedDrop,
                            targetRecordID: offer.id,
                            title: "\(offer.issuer) · \(offer.title)",
                            body: "10 分钟后定时开抢",
                            fireDate: finalFire,
                            isMustGrab: isMustGrab
                        )
                    )
                }
            }
        }

        // Deduplicate by stableID and sort by urgency (must_grab + earliest fireDate)
        var uniqueByID: [String: ScheduledReminder] = [:]
        for r in reminders {
            uniqueByID[r.stableID] = r
        }
        let sorted = uniqueByID.values.sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            if lhs.isMustGrab != rhs.isMustGrab { return lhs.isMustGrab }
            return lhs.stableID < rhs.stableID
        }

        if device == .iphone && sorted.count > iosRequestCap {
            // Preserve must_grab items first, then earliest remaining within iOS 60-request window.
            let mustGrabs = sorted.filter(\.isMustGrab)
            let others = sorted.filter { !$0.isMustGrab }
            let combined = Array((mustGrabs + others).prefix(iosRequestCap))
            return combined.sorted { $0.fireDate < $1.fireDate }
        }
        return sorted
    }

    public static func shouldScheduleNormalOn(
        device: ReminderDeviceRole,
        setting: PrimaryReminderDevice,
        syncEnabled: Bool
    ) -> Bool {
        switch setting {
        case .both:
            return true
        case .iphone:
            return device == .iphone
        case .mac:
            return device == .mac
        case .auto:
            // Default iPhone when paired (syncEnabled), Mac when sync is Off.
            return syncEnabled ? (device == .iphone) : (device == .mac)
        }
    }

    private static func makeLeadReminders(
        slotID: String,
        kind: ReminderTriggerKind,
        targetRecordID: String,
        title: String,
        bodyPrefix: String,
        deadline: Date,
        leads: [(String, TimeInterval)],
        isMustGrab: Bool,
        profile: UserProfileRecord,
        now: Date,
        horizonEnd: Date,
        localTimeZone: TimeZone
    ) -> [ScheduledReminder] {
        var out: [ScheduledReminder] = []
        for (label, offset) in leads {
            let rawFire = deadline.addingTimeInterval(-offset)
            guard rawFire > now && rawFire <= horizonEnd else { continue }
            guard let finalFire = adjustForQuietHours(
                fireDate: rawFire,
                deadline: deadline,
                isMustGrab: isMustGrab,
                profile: profile,
                localTimeZone: localTimeZone
            ), finalFire > now && finalFire < deadline else {
                continue
            }
            out.append(
                ScheduledReminder(
                    stableID: "\(slotID):\(label)",
                    kind: kind,
                    targetRecordID: targetRecordID,
                    title: title,
                    body: "\(bodyPrefix)（提前 \(label)）",
                    fireDate: finalFire,
                    isMustGrab: isMustGrab
                )
            )
        }
        return out
    }

    /// Honors configurable quiet hours (`quietStartHour`...`quietEndHour`, default 23:00–08:00).
    /// Must-grab alerts run on schedule; ordinary reminders falling inside quiet hours defer to `quietEndHour`
    /// only if the action is still before `deadline` (never delivering an expired task).
    private static func adjustForQuietHours(
        fireDate: Date,
        deadline: Date,
        isMustGrab: Bool,
        profile: UserProfileRecord,
        localTimeZone: TimeZone
    ) -> Date? {
        if isMustGrab { return fireDate }
        let start = profile.quietStartHour
        let end = profile.quietEndHour
        guard start != end else { return fireDate }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = localTimeZone
        let hour = cal.component(.hour, from: fireDate)
        let inQuiet: Bool
        if start > end {
            inQuiet = (hour >= start || hour < end)
        } else {
            inQuiet = (hour >= start && hour < end)
        }
        guard inQuiet else { return fireDate }

        // Move to quietEndHour (same morning if hour < end, otherwise next morning).
        var targetDay = fireDate
        if start > end && hour >= start {
            targetDay = cal.date(byAdding: .day, value: 1, to: fireDate) ?? fireDate
        }
        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        comps.hour = end
        comps.minute = 0
        comps.second = 0
        guard let deferred = cal.date(from: comps), deferred < deadline else {
            return nil
        }
        return deferred
    }

    private static func parseDeadlineDate(_ raw: String, timeZone: TimeZone) -> Date? {
        if let instant = ISO8601Timestamp.date(from: raw) {
            return instant
        }
        if let civil = CivilDate(isoString: raw) {
            return civil.date(in: timeZone.identifier, hour: 18, minute: 0)
        }
        return nil
    }

    private static func expandDropOpenings(_ drop: DropSchedule, from start: Date, to end: Date) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: drop.timezone) ?? TimeZone(identifier: "Asia/Shanghai")!
        var results: [Date] = []

        switch drop.cadence {
        case .oneTime:
            if let d = drop.oneTimeDate,
               let date = d.date(in: drop.timezone, hour: drop.hour, minute: drop.minute),
               date > start && date <= end {
                results.append(date)
            }
        case .daily, .weekly, .monthly:
            var cursor = cal.startOfDay(for: start)
            while cursor <= end {
                let comps = cal.dateComponents([.year, .month, .day, .weekday], from: cursor)
                // Gregorian weekday: 1=Sun, 2=Mon...7=Sat -> convert to ISO 1=Mon...7=Sun
                let isoWeekday = comps.weekday == 1 ? 7 : ((comps.weekday ?? 2) - 1)
                let matches: Bool
                switch drop.cadence {
                case .daily:
                    matches = true
                case .weekly:
                    let allowed = drop.weekdays ?? [isoWeekday]
                    matches = allowed.contains(isoWeekday)
                case .monthly:
                    let targetDay = drop.dayOfMonth ?? 1
                    matches = comps.day == targetDay
                case .oneTime:
                    matches = false
                }
                if matches {
                    var fireComps = DateComponents()
                    fireComps.year = comps.year
                    fireComps.month = comps.month
                    fireComps.day = comps.day
                    fireComps.hour = drop.hour
                    fireComps.minute = drop.minute
                    if let dt = cal.date(from: fireComps), dt > start && dt <= end {
                        results.append(dt)
                    }
                }
                guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }
        return results
    }
}
