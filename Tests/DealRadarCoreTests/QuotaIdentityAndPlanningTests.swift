import Foundation
import Testing
@testable import DealRadarCore

@Suite("Quota Identity, Deterministic Sync Dedup & Single-Pass Planning")
struct QuotaIdentityAndPlanningTests {
    private let tzSH = TimeZone(identifier: "Asia/Shanghai")!

    private func iso(_ string: String) throws -> Date {
        try #require(ISO8601Timestamp.date(from: string))
    }

    // MARK: - 1. Reproduction of Conflicting-Date Sync Quota Dedup (quota.swift)

    @Test("Conflicting dates for the same quota action deduplicate deterministically across local retries and bidirectional sync")
    func testConflictingDateQuotaDedupAcrossLocalAndSync() throws {
        let periodKey = "2026-12"
        let startTS = "2026-12-01T00:00:00Z"
        let offer = OfferRecord(
            id: "weekly",
            issuer: "Bank",
            title: "Friday",
            benefit: "10",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .weekly),
                dropSchedule: DropSchedule(
                    cadence: .weekly,
                    hour: 10,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    weekdays: [5]
                )
            ),
            trackedAt: startTS
        )

        func makeReplica(_ days: [Int], id: String = "win") throws -> ParticipationRecord {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            _ = try OfferRepository(container: db).insertOffer(offer)
            var result = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: periodKey, now: startTS)
            for day in days {
                result = try wallet.recordPeriodQuotaUse(
                    offerId: offer.id,
                    periodKey: periodKey,
                    useActionId: id,
                    occurredOn: CivilDate(year: 2026, month: 12, day: day),
                    now: "2026-12-20T00:00:00Z"
                )
            }
            return result
        }

        func openDates(_ rec: ParticipationRecord) throws -> [String] {
            CalendarPlanner.expandTrackedOccurrences(
                offers: [offer],
                participations: [rec],
                from: try iso(startTS),
                to: try iso("2026-12-31T00:00:00Z"),
                localTimeZone: tzSH
            ).map(\.localDate.isoString)
        }

        let localForward = try makeReplica([4, 11])
        let localReverse = try makeReplica([11, 4])
        let replicaA = try makeReplica([4])
        let replicaB = try makeReplica([11])
        let replicaC = try makeReplica([18])
        let replicaOther = try makeReplica([11], id: "other")

        let syncAB = SyncMergeRules.mergeParticipation(local: replicaA, remote: replicaB)
        let syncBA = SyncMergeRules.mergeParticipation(local: replicaB, remote: replicaA)
        let sameDay = SyncMergeRules.mergeParticipation(local: replicaA, remote: replicaA)
        let distinct = SyncMergeRules.mergeParticipation(local: replicaA, remote: replicaOther)

        // Associativity across 3 conflicting replicas.
        let assocLeft = SyncMergeRules.mergeParticipation(
            local: SyncMergeRules.mergeParticipation(local: replicaA, remote: replicaB),
            remote: replicaC
        )
        let assocRight = SyncMergeRules.mergeParticipation(
            local: replicaA,
            remote: SyncMergeRules.mergeParticipation(local: replicaB, remote: replicaC)
        )

        #expect(localForward.quotaUseIds == ["2026-12-04::win"])
        #expect(localReverse.quotaUseIds == ["2026-12-04::win"])
        #expect(syncAB.quotaUseIds == ["2026-12-04::win"])
        #expect(syncBA.quotaUseIds == ["2026-12-04::win"])
        #expect(sameDay.quotaUseIds == ["2026-12-04::win"])
        #expect(assocLeft.quotaUseIds == ["2026-12-04::win"])
        #expect(assocRight.quotaUseIds == ["2026-12-04::win"])
        #expect(distinct.quotaUseIds == ["2026-12-04::win", "2026-12-11::other"])

        let expectedSingleUseDates = ["2026-12-11", "2026-12-18", "2026-12-25"]
        #expect(try openDates(localForward) == expectedSingleUseDates)
        #expect(try openDates(syncAB) == expectedSingleUseDates)
        #expect(try openDates(syncBA) == expectedSingleUseDates)
        #expect(try openDates(sameDay) == expectedSingleUseDates)
        #expect(try openDates(distinct) == ["2026-12-18", "2026-12-25"])

        // End-to-end SyncApplier inbound batch convergence.
        let dbA = try DatabaseContainer(inMemory: true)
        _ = try OfferRepository(container: dbA).insertOffer(offer)
        let walletA = WalletRepository(container: dbA)
        _ = try walletA.enableTrackingAndReminders(offerId: offer.id, periodKey: periodKey, now: startTS)
        _ = try walletA.recordPeriodQuotaUse(
            offerId: offer.id,
            periodKey: periodKey,
            useActionId: "win",
            occurredOn: CivilDate(year: 2026, month: 12, day: 11),
            now: "2026-12-20T00:00:00Z"
        )
        try SyncApplier(container: dbA).applyCloudKitBatch(CloudKitInboundBatch(participations: [replicaA]))
        let converged = try #require(try walletA.fetchParticipation(offerId: offer.id, periodKey: periodKey))
        #expect(converged.quotaUseIds == ["2026-12-04::win"])
        #expect(try openDates(converged) == expectedSingleUseDates)
    }

    // MARK: - 2. Dated vs Undated Merge & Un-normalized Input Validation

    @Test("Dated quota use wins over undated entry for the same action and duplicate actions in raw JSON never double-counts")
    func testDatedWinsOverUndatedAndDuplicateInputSingleCount() throws {
        let offer = OfferRecord(
            id: "weekly-dated-undated",
            issuer: "Bank",
            title: "Friday Weekly",
            benefit: "10",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .weekly),
                dropSchedule: DropSchedule(
                    cadence: .weekly,
                    hour: 10,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    weekdays: [5]
                )
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )

        let undated = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            quotaUseIds: ["win"]
        )
        let dated = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            quotaUseIds: ["2026-12-11::win"]
        )

        #expect(SyncMergeRules.mergeParticipation(local: undated, remote: dated).quotaUseIds == ["2026-12-11::win"])
        #expect(SyncMergeRules.mergeParticipation(local: dated, remote: undated).quotaUseIds == ["2026-12-11::win"])

        // Simulate duplicate actions in raw JSON straight from SQLite/CloudKit.
        var unmerged = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            trackingEnabled: true
        )
        unmerged.quotaUseIdsJSON = #"["2026-12-04::win","2026-12-11::win"]"#

        let unmergedOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer],
            participations: [unmerged],
            from: try iso("2026-12-01T00:00:00Z"),
            to: try iso("2026-12-31T00:00:00Z"),
            localTimeZone: tzSH
        )
        #expect(unmergedOcc.map(\.localDate.isoString) == ["2026-12-11", "2026-12-18", "2026-12-25"])
        #expect(quotaUseCount(
            for: unmerged,
            quota: PeriodQuota(count: 2, period: .total),
            participations: [unmerged]
        ) == 1)

        // Cross-period deduplication of same action ID (dated in Oct + undated in Dec).
        let oct = ParticipationRecord(
            offerId: "o-cross",
            periodKey: "2026-10",
            quotaUseIds: ["2026-10-05::shared", "2026-10-06::other"]
        )
        let dec = ParticipationRecord(
            offerId: "o-cross",
            periodKey: "2026-12",
            quotaUseIds: ["shared"]
        )
        #expect(quotaUseCount(for: dec, quota: PeriodQuota(count: 2, period: .quarterly), participations: [oct, dec]) == 2)
        #expect(quotaUseCount(for: dec, quota: PeriodQuota(count: 2, period: .total), participations: [oct, dec]) == 2)
        #expect(quotaUseCount(for: dec, quota: PeriodQuota(count: 2, period: .monthly), participations: [oct, dec]) == 1)
    }

    // MARK: - 3. Opaque Action IDs & Strict Date Prefix Parsing

    @Test("Opaque action IDs with colons, non-dates, or invalid calendar dates are preserved without false collisions")
    func testOpaqueQuotaActionIDsPreserved() throws {
        // Invalid calendar dates & malformed prefixes must NOT parse as dated uses.
        #expect(ParticipationRecord.parseQuotaUse("0123456789::win").occurredOn == nil)
        #expect(ParticipationRecord.parseQuotaUse("2026-02-29::win").occurredOn == nil)
        #expect(ParticipationRecord.parseQuotaUse(" 2026-1-04::win").occurredOn == nil)
        #expect(ParticipationRecord.parseQuotaUse("2026-12-04::").occurredOn == nil)
        #expect(ParticipationRecord.parseQuotaUse("use-2026-12-04").occurredOn == nil)

        // Valid leap-day date and opaque action ID containing "::" must parse cleanly.
        #expect(ParticipationRecord.parseQuotaUse("2024-02-29::win").occurredOn == CivilDate(year: 2024, month: 2, day: 29))
        #expect(ParticipationRecord.parseQuotaUse("2026-12-04::foo::bar").occurredOn == CivilDate(year: 2026, month: 12, day: 4))

        // Opaque "0123456789::win" must NOT block recording action "win" on the same participation!
        let offer = OfferRecord(
            id: "opaque-offer",
            issuer: "Bank",
            title: "Opaque Test",
            benefit: "10",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 2, period: .monthly)
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let db = try DatabaseContainer(inMemory: true)
        _ = try OfferRepository(container: db).insertOffer(offer)
        let wallet = WalletRepository(container: db)
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: "2026-12-01T00:00:00Z")

        var rec = try wallet.recordPeriodQuotaUse(
            offerId: offer.id,
            periodKey: "2026-12",
            useActionId: "0123456789::win",
            now: "2026-12-04T10:00:00Z"
        )
        rec = try wallet.recordPeriodQuotaUse(
            offerId: offer.id,
            periodKey: "2026-12",
            useActionId: "win",
            now: "2026-12-05T10:00:00Z"
        )
        #expect(rec.quotaUseIds == ["0123456789::win", "win"])

        // Action ID containing "::" deduplicates by its opaque action identity when dates conflict.
        let p1 = ParticipationRecord(offerId: offer.id, periodKey: "2026-12", quotaUseIds: ["2026-12-04::foo::bar"])
        let p2 = ParticipationRecord(offerId: offer.id, periodKey: "2026-12", quotaUseIds: ["2026-12-11::foo::bar"])
        #expect(SyncMergeRules.mergeParticipation(local: p1, remote: p2).quotaUseIds == ["2026-12-04::foo::bar"])

        // Whitespace-only action ID is rejected; embedded out-of-period date is rejected.
        #expect(throws: WriteConflict.inactive) {
            try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-12", useActionId: "   ", now: "2026-12-05T10:00:00Z")
        }
        #expect(throws: WriteConflict.stale("quota_period")) {
            try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-12", useActionId: "2026-11-30::late", now: "2026-12-05T10:00:00Z")
        }
    }

    // MARK: - 4. ISO Week Year-Boundary, Card Isolation & Personal Reminder Single-Pass Quota

    @Test("ISO week year-boundary, card isolation, and personal reminders respect single-pass quota aggregation")
    func testYearBoundaryWeeklyQuotaCardIsolationAndPersonalReminders() throws {
        let offer = OfferRecord(
            id: "cross-year-weekly",
            issuer: "CMB",
            title: "Friday Drop",
            benefit: "CNY 20",
            category: .timedDrop,
            deadline: "2027-01-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .weekly),
                dropSchedule: DropSchedule(
                    cadence: .weekly,
                    hour: 10,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    weekdays: [5]
                )
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )

        // Mon 2026-12-28 and Fri 2027-01-01 are BOTH in ISO week 2026-W53!
        let card1Dec = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: "card-1",
            trackingEnabled: false,
            quotaUseIds: [ParticipationRecord.QuotaUse(actionId: "win-w53", occurredOn: CivilDate(year: 2026, month: 12, day: 28)).encoded]
        )
        let card1Jan = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2027-01",
            subjectHoldingId: "card-1",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                PersonalReminderTime(id: "pr-jan1", fireAt: "2027-01-01T08:00:00+08:00", timeZone: "Asia/Shanghai", label: "W53 reminder"),
                PersonalReminderTime(id: "pr-jan8", fireAt: "2027-01-08T08:00:00+08:00", timeZone: "Asia/Shanghai", label: "W01 reminder")
            ]
        )
        let card2Jan = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2027-01",
            subjectHoldingId: "card-2",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                PersonalReminderTime(id: "pr-c2-jan1", fireAt: "2027-01-01T08:00:00+08:00", timeZone: "Asia/Shanghai", label: "Card 2 W53")
            ]
        )

        let allParts = [card1Dec, card1Jan, card2Jan]
        let now = try iso("2026-12-30T09:00:00+08:00")
        let end = try iso("2027-01-15T23:59:59+08:00")

        let occ = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer],
            participations: allParts,
            from: now,
            to: end,
            localTimeZone: tzSH
        )
        let card1Dates = occ.filter { $0.participationID == card1Jan.id }.map(\.localDate.isoString)
        let card2Dates = occ.filter { $0.participationID == card2Jan.id }.map(\.localDate.isoString)
        #expect(card1Dates == ["2027-01-08", "2027-01-15"])
        #expect(card2Dates == ["2027-01-01", "2027-01-08", "2027-01-15"])

        let reminders = CalendarPlanner.planReminders(
            offers: [offer],
            participations: allParts,
            entitlements: [],
            profile: UserProfileRecord(primaryReminderDevice: .iphone),
            device: .iphone,
            syncEnabled: true,
            now: now,
            horizonDays: 20,
            localTimeZone: tzSH
        )
        let personalSlotKeys = Set(reminders.compactMap { r -> String? in
            guard case .trackedOccurrence(let id) = r.eventIdentity, id.kind == .personalReminder else { return nil }
            return id.slotKey
        })
        // card-1 Jan 1 personal reminder is suppressed by cross-month W53 quota; card-1 Jan 8 and card-2 Jan 1 stay active!
        #expect(!personalSlotKeys.contains("pr-jan1"))
        #expect(personalSlotKeys.contains("pr-jan8"))
        #expect(personalSlotKeys.contains("pr-c2-jan1"))
    }

    // MARK: - 5. changeOccurrence Single-Row Expansion with Cross-Period Quota, Card Isolation & Undo

    @Test("changeOccurrence enforces cross-period quota per card, allows undo when exhausted, and rejects stale/expired submissions")
    func testChangeOccurrenceCrossPeriodQuotaAndCardIsolation() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-change-occ-total",
            issuer: "BOC",
            title: "Twice Overall Multi-Card",
            benefit: "CNY 50",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-15",
                periodQuota: PeriodQuota(count: 2, period: .total),
                dropSchedule: DropSchedule(
                    cadence: .weekly,
                    hour: 10,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    weekdays: [5]
                )
            ),
            trackedAt: "2026-10-01T00:00:00Z"
        ))

        // Card 1 exhausts total cap of 2 across Oct + Nov.
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-10", subjectHoldingId: "card-1", now: "2026-10-01T00:00:00Z")
        _ = try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-10", subjectHoldingId: "card-1", useActionId: "c1-oct", now: "2026-10-05T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "card-1", now: "2026-11-01T00:00:00Z")
        _ = try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "card-1", useActionId: "c1-nov", now: "2026-11-05T00:00:00Z")
        let card1Dec = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: "card-1", now: "2026-12-01T00:00:00Z")

        // Card 2 has only 1 use in Nov -> still has quota in Dec!
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "card-2", now: "2026-11-01T00:00:00Z")
        _ = try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "card-2", useActionId: "c2-nov", now: "2026-11-05T00:00:00Z")
        let card2Dec = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: "card-2", now: "2026-12-01T00:00:00Z")

        // Nil-card scope also exhausts total cap of 2 across Oct + Nov.
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-10", subjectHoldingId: nil, now: "2026-10-01T00:00:00Z")
        _ = try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-10", subjectHoldingId: nil, useActionId: "nil-oct", now: "2026-10-05T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: nil, now: "2026-11-01T00:00:00Z")
        _ = try wallet.recordPeriodQuotaUse(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: nil, useActionId: "nil-nov", now: "2026-11-05T00:00:00Z")
        let nilDec = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: nil, now: "2026-12-01T00:00:00Z")

        let c1Drop = OccurrenceIdentity(participationID: card1Dec.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-11@10:00")
        let c2Drop = OccurrenceIdentity(participationID: card2Dec.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-11@10:00")
        let nilDrop = OccurrenceIdentity(participationID: nilDec.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-11@10:00")

        // Exhausted card-1 and nil-card scopes are blocked.
        #expect(throws: WriteConflict.inactive) {
            try wallet.changeOccurrence(c1Drop, to: .enrolled, basedOn: card1Dec, now: "2026-12-10T09:00:00+08:00")
        }
        #expect(throws: WriteConflict.inactive) {
            try wallet.changeOccurrence(nilDrop, to: .enrolled, basedOn: nilDec, now: "2026-12-10T09:00:00+08:00")
        }

        // Card-2 succeeds, then stale base fails, then after exhausting quota undo still succeeds.
        let c2Enrolled = try wallet.changeOccurrence(c2Drop, to: .enrolled, basedOn: card2Dec, now: "2026-12-10T09:00:00+08:00")
        #expect(c2Enrolled.occurrenceState(for: c2Drop)?.status == .enrolled)

        #expect(throws: WriteConflict.stale(c2Drop.stateKey)) {
            try wallet.changeOccurrence(c2Drop, to: .skipped, basedOn: card2Dec, now: "2026-12-10T09:05:00+08:00")
        }

        let c2Exhausted = try wallet.recordPeriodQuotaUse(
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: "card-2",
            useActionId: "c2-dec",
            now: "2026-12-10T09:10:00+08:00"
        )
        // Historical enrolled occurrence remains on calendar even after quota exhaustion.
        let allParts = try wallet.fetchParticipations(offerId: offer.id)
        let calEvents = CalendarPlanner.planCalendarEvents(
            offers: [offer],
            participations: allParts,
            entitlements: [],
            year: 2026,
            month: 12,
            localTimeZone: tzSH
        )
        #expect(calEvents.contains(where: { $0.localDate == CivilDate(year: 2026, month: 12, day: 11) && $0.subtitle == "已报名" }))

        // Undoing the already-enrolled Dec 11 occurrence is still permitted before slot expiry.
        let c2Undone = try wallet.changeOccurrence(c2Drop, to: .notEnrolled, basedOn: c2Exhausted, now: "2026-12-10T09:15:00+08:00")
        #expect(c2Undone.occurrenceState(for: c2Drop)?.status == .notEnrolled)

        // Past-deadline submission on an open card is rejected as stale.
        let c2Dec18 = OccurrenceIdentity(participationID: card2Dec.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-18@10:00")
        let openCard = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: "card-3", now: "2026-12-01T00:00:00Z")
        let openPastDrop = OccurrenceIdentity(participationID: openCard.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-04@10:00")
        #expect(throws: WriteConflict.stale(openPastDrop.stateKey)) {
            try wallet.changeOccurrence(openPastDrop, to: .enrolled, basedOn: openCard, now: "2026-12-10T09:00:00+08:00")
        }
        // Exhausted card-2 cannot enroll Dec 18 either.
        #expect(throws: WriteConflict.inactive) {
            try wallet.changeOccurrence(c2Dec18, to: .enrolled, basedOn: c2Undone, now: "2026-12-10T09:20:00+08:00")
        }
    }
}

func quotaUseCount(for part: ParticipationRecord, quota: PeriodQuota, participations: [ParticipationRecord]) -> Int {
    CalendarPlanner.QuotaIndex(participations: participations, periodsByOfferID: [part.offerId: quota.period])
        .count(for: part, quota: quota)
}
