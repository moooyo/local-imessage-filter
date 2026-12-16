import Foundation
import Testing
@testable import DealRadarCore

@Suite("Occurrence storage and projection inputs")
struct OccurrenceStorageTests {
    let t0 = "2026-12-10T08:00:00.000Z"
    let t1 = "2026-12-10T08:10:00.000Z"
    let t2 = "2026-12-10T08:20:00.000Z"

    @Test func independentFridaysConvergeAfterReopeningAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("weekly.sqlite")
        let mac = try DatabaseContainer(databaseURL: url)
        let phone = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: mac)
        let mobile = WalletRepository(container: phone)
        let offer = try OfferRepository(container: mac).insertOffer(OfferRecord(
            issuer: "Sample", title: "Fridays", benefit: "10", category: .timedDrop, deadline: "2026-12-31",
            planningRules: .init(dropSchedule: .init(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5]))))
        let base = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        try SyncApplier(container: phone).applyCloudKitBatch(.init(offers: [offer], participations: [base]))
        func friday(_ day: Int) -> OccurrenceIdentity {
            OccurrenceIdentity(participationID: base.id, offerID: offer.id, periodKey: base.periodKey,
                               kind: .timedDrop, slotKey: "2026-12-\(day)@10:00")
        }
        #expect(throws: WriteConflict.stale(friday(19).stateKey)) {
            try wallet.changeOccurrence(friday(19), to: .skipped, basedOn: base, now: t1)
        }
        let first = try wallet.changeOccurrence(friday(18), to: .skipped, basedOn: base, now: t1)
        let second = try mobile.changeOccurrence(friday(25), to: .enrolled, basedOn: base, now: t1)
        let decoded = try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(second)))
        for (store, incoming) in [(mac, decoded), (phone, first)] {
            let sync = SyncApplier(container: store)
            for _ in 0..<2 { try sync.applyCloudKitBatch(.init(participations: [incoming])) }
            let merged = try #require(try WalletRepository(container: store).fetchParticipation(offerId: offer.id, periodKey: base.periodKey))
            #expect(merged.occurrenceState(for: friday(18))?.status == .skipped)
            #expect(merged.occurrenceState(for: friday(25))?.status == .enrolled)
            #expect(merged.syncDirty)
        }
        #expect(throws: WriteConflict.stale(friday(18).stateKey)) {
            try wallet.changeOccurrence(friday(18), to: .enrolled, basedOn: base, now: t2)
        }
        let undo = try wallet.changeOccurrence(friday(18), to: .notEnrolled, basedOn: first, now: t2)
        let reopened = try DatabaseContainer(databaseURL: url)
        try SyncApplier(container: reopened).applyCloudKitBatch(.init(participations: [first]))
        let result = try #require(try WalletRepository(container: reopened).fetchParticipation(offerId: offer.id, periodKey: base.periodKey))
        #expect(result.occurrenceStates == undo.occurrenceStates)
        #expect(result.occurrenceState(for: friday(18))?.status == .notEnrolled)
        #expect(result.occurrenceState(for: friday(25))?.status == .enrolled)
    }

    @Test func explicitEnrollmentWindowsStayIndependentAcrossZones() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let rules = OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-18T02:00:00Z",
                                        additionalEnrollmentDeadlines: ["2026-12-25", "2027-01-01"])
        let offer = try OfferRepository(container: db).insertOffer(OfferRecord(
            issuer: "Sample", title: "Registration", benefit: "10", category: .taskCampaign, planningRules: rules))
        let joined = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        let start = try #require(ISO8601Timestamp.date(from: t0))
        func slots(_ part: ParticipationRecord, _ zone: String) -> [OccurrenceIdentity] {
            CalendarPlanner.expandTrackedOccurrences(offers: [offer], participations: [part], from: start,
                to: start.addingTimeInterval(30 * 86400), localTimeZone: TimeZone(identifier: zone)!).map(\.identity)
        }
        let available = slots(joined, "Asia/Shanghai")
        #expect(available.map(\.slotKey) == ["2026-12-18@10:00", "2026-12-25"])
        #expect(available == slots(joined, "America/New_York"))
        let enrolled = try wallet.changeOccurrence(try #require(available.first), to: .enrolled, basedOn: joined, now: t1)
        #expect(slots(enrolled, "Asia/Shanghai").map(\.slotKey) == ["2026-12-25"])
    }

    @Test func stopPreservesHistoryAndInvalidatesLiveDrafts() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let offer = try OfferRepository(container: db).insertOffer(OfferRecord(
            issuer: "Sample", title: "Fridays", benefit: "10", category: .taskCampaign))
        let base = try wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-12", now: t0)
        let reminder = PersonalReminderTime(fireAt: "2026-12-20T08:00:00.000Z")
        let edited = try wallet.savePersonalReminder(reminder, basedOn: base, now: t1)
        let decoded = try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(edited)))
        #expect(decoded.personalReminders.first?.id == reminder.id)
        try wallet.stopTracking(offerId: offer.id, now: t2)
        try SyncApplier(container: db).applyCloudKitBatch(.init(participations: [decoded]))
        let stopped = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: base.periodKey))
        #expect(stopped.enrollmentState == .enrolled && !stopped.trackingEnabled)
        #expect(stopped.personalReminders.first?.deletedAt == t2)
        #expect(throws: WriteConflict.inactive) { try wallet.savePersonalReminder(reminder, basedOn: base) }
        let late = try wallet.confirmEnrollment(offerId: offer.id, periodKey: base.periodKey, isUserAction: false, sourceId: "late")
        #expect(!late.trackingEnabled && late.sourceIds.contains("late"))
    }

    @Test func missingMeasurementsNeverCreateCheckpoints() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let account = EntitlementRecord(family: .pointsMilesAccount, issuer: "Sample", title: "Miles", valueDisplay: "Unknown")
        try wallet.grantEntitlements([account])
        let unavailable = try wallet.recordAirlineRefresh(basedOn: account, verifiedMetadata: nil, now: t0)
        #expect(unavailable.logs.isEmpty && unavailable.airlineMetadata.sessionNeedsReauth)
        let incomplete = try wallet.recordAirlineRefresh(basedOn: unavailable, verifiedMetadata: .init(eliteTier: "Silver"), now: t1)
        #expect(incomplete.logs.isEmpty)
        let miles = ScaledQuantity(minorUnits: 80000, unit: .miles)
        let batch = EntitlementBucket(label: "Miles", quantity: miles, expiresAt: CivilDate(isoString: "2026-12-20"))
        let verified = try wallet.recordAirlineRefresh(basedOn: incomplete, verifiedMetadata: incomplete.airlineMetadata,
                                                       redeemableBatches: [batch], availableMiles: miles, now: t2)
        let stale = try wallet.recordAirlineRefresh(basedOn: verified, verifiedMetadata: nil)
        #expect(stale.logs == verified.logs && stale.buckets == [batch])
        #expect(stale.airlineMetadata.lastRefreshedAt == t2 && stale.airlineMetadata.sessionNeedsReauth)
        let correction = EntitlementLogEntry(kind: .calibration, deltaMinorUnits: 50000, unit: .miles, origin: .manualMac)
        let calibrated = try wallet.recordBalanceCheckpoint(entitlementId: account.id, checkpoint: correction, isUserCalibration: true, basedOn: stale)
        #expect(calibrated.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(throws: WriteConflict.stale("airline")) {
            try wallet.recordAirlineRefresh(basedOn: stale, verifiedMetadata: stale.airlineMetadata, availableMiles: miles)
        }
    }

    @Test func payoutAndProfileFieldsSurviveTransport() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let profile = try wallet.updateUserProfile(daytimeReminderHour: 11)
        #expect(try wallet.fetchUserProfile().daytimeReminderHour == 11)
        #expect(CloudKitRecordCodec.decodeUserProfile(from: CloudKitRecordCodec.encode(profile))?.daytimeReminderHour == 11)
        let promise = EntitlementRecord(family: .voucherInstance, issuer: "Sample", title: "Reward", valueDisplay: "10",
                                        expectedPayoutDeadline: "2026-12-31", state: .promised)
        try wallet.grantEntitlements([promise])
        let stored = try #require(try wallet.fetchEntitlement(id: promise.id))
        let remote = CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode(stored))
        #expect(remote?.expectedPayoutDeadline == "2026-12-31")
    }
}
