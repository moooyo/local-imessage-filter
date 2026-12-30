import Foundation
import GRDB

extension ParticipationRecord {
    public enum CardPeriod: Int, Sendable {
        case current, upcoming, past
    }

    /// A closed period remains addressable for late receipts and unsettled rewards.
    public func cardPeriod(for offer: OfferRecord, at instant: Date) -> CardPeriod {
        guard subjectHoldingId != nil else { return .current }
        if OfferVisibility.hasEnded(offer, now: instant) { return .past }
        guard let bounds = CalendarPlanner.periodBounds(for: periodKey) else { return .current }
        let zone = CalendarPlanner.governingTimeZone(for: offer)
        let today = CalendarPlanner.civilDate(of: instant, in: zone)
        if today < bounds.start {
            if let start = bounds.start.date(in: zone.identifier, hour: 0), OfferVisibility.hasEnded(offer, now: start) { return .past }
            return .upcoming
        }
        return today > bounds.end ? .past : .current
    }

    func acceptsSpend(on day: CivilDate, offer: OfferRecord) -> Bool {
        guard enrollmentState != .skipped, let bounds = CalendarPlanner.periodBounds(for: periodKey),
              (bounds.start...bounds.end).contains(day) else { return false }
        guard let cutoff = CalendarPlanner.offerValidityCutoff(for: offer) else { return true }
        let zone = CalendarPlanner.governingTimeZone(for: offer)
        guard let start = day.date(in: zone.identifier, hour: 0) else { return false }
        return start < cutoff
    }

    fileprivate var confirmedSignup: Bool {
        enrollmentState == .enrolled || confirmedSignupAt != nil
    }
}

extension WalletRepository {
    /// Only explicitly tracked, verified monthly spend plans can open a new period. Neither a
    /// marketing label, signup frequency nor a receipt on its own implies monthly renewal.
    @discardableResult
    public func prepareMonthlyCardPeriods(at instant: Date) throws -> Int {
        // Avoid reserving the writer on every UI refresh and incoming bank notice.
        let pending = try db.read { db in try !Self.monthlySpendSeeds(in: db, at: instant).isEmpty }
        guard pending else { return 0 }
        return try db.write { db in
            // Recheck the same predicates atomically with insertion (startup and capture can race).
            let seeds = try Self.monthlySpendSeeds(in: db, at: instant)
            for seed in seeds { try seed.insert(db) }
            return seeds.count
        }
    }

    private static func monthlySpendSeeds(in db: Database, at instant: Date) throws -> [ParticipationRecord] {
        let offers = try OfferRecord.fetchAll(db, sql: """
            SELECT * FROM offers WHERE id IN (
                SELECT offer_id FROM participations WHERE tracking_enabled = 1
                  AND tracking_source = 'explicit' AND subject_holding_id IS NOT NULL
            ) AND deleted_at IS NULL AND tracking_state = 'explicit_tracked'
              AND instr(planning_json, '"resetsSpendMonthly"') > 0
            """)
        guard !offers.isEmpty else { return [] }
        let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
        let holdings = try HoldingRecord.filter(Column("active") == true).fetchAll(db)
        let cards = Set(holdings.filter { $0.kind == .card }.map(\.id))
        var seeds: [ParticipationRecord] = []
        for offer in offers {
            guard let rules = offer.planningRules, rules.resetsSpendMonthly == true,
                  rules.tiers?.isEmpty == false,
                  !profile.ignoredSeriesKeys.contains(offer.effectiveSeriesKey),
                  CalendarPlanner.evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile) != .ineligible,
                  CalendarPlanner.isLongTermDeadline(offer.deadline) ||
                    CalendarPlanner.offerValidityCutoff(for: offer).map({ instant < $0 }) == true else { continue }
            let day = CalendarPlanner.civilDate(of: instant, in: CalendarPlanner.governingTimeZone(for: offer))
            let month = String(day.isoString.prefix(7))
            let periods = try ParticipationRecord.filter(Column("offer_id") == offer.id)
                .order(Column("period_key").desc).fetchAll(db)
            for (scope, history) in Dictionary(grouping: periods, by: \.subjectHoldingId) {
                guard let cardID = scope, cards.contains(cardID),
                      let last = history.first(where: {
                          $0.periodKey.count == 7 && $0.periodKey <= month && CalendarPlanner.periodBounds(for: $0.periodKey) != nil
                      }),
                      last.periodKey < month, last.trackingEnabled, last.trackingSource == .explicit else { continue }
                let enrolled = rules.enrollmentCycle == .oneTime && history.contains {
                    ($0.periodKey == "one_time" || $0.periodKey < month) && $0.enrollmentState != .skipped && $0.confirmedSignup
                }
                // Fresh period identity, no copied logs, quota uses, alarms, or receipt provenance.
                var seed = ParticipationRecord(
                    offerId: offer.id, periodKey: month, subjectHoldingId: cardID,
                    enrollmentState: enrolled ? .enrolled : .notEnrolled,
                    trackingEnabled: true, trackingSource: .explicit, trackingGeneration: 1,
                    reminderLevel: last.reminderLevel, createdAt: ISO8601Timestamp.string(from: instant)
                )
                if enrolled, let bounds = CalendarPlanner.periodBounds(for: month),
                   let start = bounds.start.date(in: CalendarPlanner.governingTimeZone(for: offer).identifier, hour: 0) {
                    // A prior one-time signup covers the full month, including notices before first launch.
                    seed.enrollmentConfirmedAt = ISO8601Timestamp.string(from: start)
                }
                seeds.append(seed)
            }
        }
        return seeds
    }
}
