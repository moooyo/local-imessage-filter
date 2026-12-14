import Foundation

/// Post-commit `DealRepository.changes()` subscribers that automatically keep expiry notifications
/// and WidgetKit snapshots in sync across every write chokepoint (eliminating forgotten manual side effects).
public enum DealRepositorySubscribers {

    /// Reconciles local expiry reminders whenever deals are created, modified, soft-deleted,
    /// or when reminder lead-time settings change.
    public static func startNotificationSubscriber(
        repository: DealRepository,
        notifications: NotificationService
    ) -> Task<Void, Never> {
        // Register continuation synchronously BEFORE spawning the consumer Task (zero startup race).
        let stream = repository.changes()
        return Task {
            for await change in stream {
                if Task.isCancelled { break }
                switch change {
                case .dealsUpserted(let ids, _):
                    let leadHours = await repository.loadSettings().expiryReminderLeadTime.rawValue
                    for id in ids {
                        guard let deal = await repository.loadDeal(id: id) else {
                            notifications.cancelReminders(for: id)
                            continue
                        }
                        if deal.isDeleted || !deal.isActionable || deal.isEffectivelyExpired() {
                            notifications.cancelReminders(for: id)
                        } else {
                            notifications.scheduleExpiryReminder(for: deal, leadHours: leadHours)
                        }
                    }

                case .dealsSoftDeleted(let ids, _):
                    for id in ids {
                        notifications.cancelReminders(for: id)
                    }

                case .progressUpdated(let dealID, _, _):
                    if let deal = await repository.loadDeal(id: dealID),
                       deal.isDeleted || !deal.isActionable {
                        notifications.cancelReminders(for: dealID)
                    }

                case .settingsChanged(let settings):
                    let leadHours = settings.expiryReminderLeadTime.rawValue
                    if let all = try? await repository.loadAllDeals() {
                        for deal in all {
                            if deal.isActionable && !deal.isEffectivelyExpired() {
                                notifications.scheduleExpiryReminder(for: deal, leadHours: leadHours)
                            } else {
                                notifications.cancelReminders(for: deal.id)
                            }
                        }
                    }

                case .mileageAccountsChanged(let ids, _):
                    for id in ids {
                        if let account = await repository.loadMileageAccount(id: id), !account.isDeleted {
                            notifications.reconcileMileageExpiryReminders(for: account)
                        } else {
                            notifications.cancelMileageExpiryReminders(for: id)
                        }
                    }

                default:
                    break
                }
            }
        }
    }
}
