import CloudKit
import Foundation
import Testing
@testable import DealRadarCore

@Suite("Campaign tracking convergence (#10) and automatic-tracking undo (#16)")
struct TrackingConvergenceAndUndoTests {
    private let t0 = "2026-12-10T08:00:00.000Z"
    private let t1 = "2026-12-10T08:30:00.000Z"
    private let t2 = "2026-12-10T09:00:00.000Z"
    private let t3 = "2026-12-10T09:05:00.000Z"
    private let t4 = "2026-12-10T09:10:00.000Z"
    private let t5 = "2026-12-10T09:15:00.000Z"
    private let t6 = "2026-12-10T09:20:00.000Z"

    private struct Replica {
        let container: DatabaseContainer
        let offers: OfferRepository
        let wallet: WalletRepository
        let sources: SourceRepository
        let sync: SyncApplier

        init() throws {
            let db = try DatabaseContainer(inMemory: true)
            container = db
            offers = OfferRepository(container: db)
            wallet = WalletRepository(container: db)
            sources = SourceRepository(container: db)
            sync = SyncApplier(container: db)
        }

        func wireDirtyBatch() throws -> (CloudKitInboundBatch, [SyncedRecordAck], [PendingCKDelete]) {
            let dirty = try sync.fetchDirtyRecords()
            let ckOffers = dirty.offers.map { CloudKitRecordCodec.encode($0) }
            let ckParts = dirty.participations.map { CloudKitRecordCodec.encode($0) }
            let ckEnts = dirty.entitlements.map { CloudKitRecordCodec.encode($0) }
            let ckHoldings = dirty.holdings.map { CloudKitRecordCodec.encode($0) }
            let ckProfiles = dirty.userProfiles.map { CloudKitRecordCodec.encode($0) }

            let batch = CloudKitInboundBatch(
                userProfiles: ckProfiles.compactMap { CloudKitRecordCodec.decodeUserProfile(from: $0) },
                holdings: ckHoldings.compactMap { CloudKitRecordCodec.decodeHolding(from: $0) },
                offers: ckOffers.compactMap { CloudKitRecordCodec.decodeOffer(from: $0) },
                participations: ckParts.compactMap { CloudKitRecordCodec.decodeParticipation(from: $0) },
                entitlements: ckEnts.compactMap { CloudKitRecordCodec.decodeEntitlement(from: $0) },
                deletedRecordIDs: dirty.pendingDeletes
            )

            var acks: [SyncedRecordAck] = []
            for (rec, ck) in zip(dirty.offers, ckOffers) {
                acks.append(.init(tableName: OfferRecord.databaseTableName, id: rec.id, sentLocalRevision: rec.localRevision, ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: ck)))
            }
            for (rec, ck) in zip(dirty.participations, ckParts) {
                acks.append(.init(tableName: ParticipationRecord.databaseTableName, id: rec.id, sentLocalRevision: rec.localRevision, ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: ck)))
            }
            for (rec, ck) in zip(dirty.entitlements, ckEnts) {
                acks.append(.init(tableName: EntitlementRecord.databaseTableName, id: rec.id, sentLocalRevision: rec.localRevision, ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: ck)))
            }
            for (rec, ck) in zip(dirty.holdings, ckHoldings) {
                acks.append(.init(tableName: HoldingRecord.databaseTableName, id: rec.id, sentLocalRevision: rec.localRevision, ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: ck)))
            }
            for (rec, ck) in zip(dirty.userProfiles, ckProfiles) {
                acks.append(.init(tableName: UserProfileRecord.databaseTableName, id: rec.id, sentLocalRevision: rec.localRevision, ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: ck)))
            }
            return (batch, acks, dirty.pendingDeletes)
        }

        func pushDirty(to peer: Replica, now: String) throws {
            let (batch, acks, deletes) = try wireDirtyBatch()
            _ = try peer.sync.applyCloudKitBatch(batch, now: now)
            _ = try sync.markSyncedIfRevisionMatches(acks: acks, acknowledgedDeletes: deletes, now: now)
        }

        func syncBidirectionally(with peer: Replica, now: String) throws {
            try pushDirty(to: peer, now: now)
            try peer.pushDirty(to: self, now: now)
            try pushDirty(to: peer, now: now)
            try peer.pushDirty(to: self, now: now)
        }
    }

    private func makeOffer(_ id: String = "offer-track") -> OfferRecord {
        OfferRecord(
            id: id,
            issuer: "SyntheticBank",
            title: "Monthly Spend Challenge",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            cadence: "monthly",
            deadline: "2027-03-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2027-01-20"
            ),
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        )
    }

    private func wireOffer(_ offer: OfferRecord) throws -> OfferRecord {
        try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(offer)))
    }

    private func wireParticipation(_ part: ParticipationRecord) throws -> ParticipationRecord {
        try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(part)))
    }

    // MARK: - #10: Offline Stop vs Late Offline Explicit Join (Order-Independent)

    enum DeliveryOrder: CaseIterable {
        case macFirst
        case phoneFirst
        case childBeforeParentThenStaleReplay
        case parentBeforeChildThenStaleReplay
    }

    @Test(
        "#10: Late explicit join resumes campaign and only chosen period across all delivery orders and stale replays",
        arguments: DeliveryOrder.allCases
    )
    func offlineStopVsLaterExplicitJoinConvergesWithoutSplitBrain(order: DeliveryOrder) throws {
        let mac = try Replica()
        let iphone = try Replica()

        let offer = try mac.offers.insertOffer(makeOffer("offer-10-\(order)"))
        let initialDec = try mac.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t0
        )
        try mac.syncBidirectionally(with: iphone, now: t0)

        // Offline on iPhone before Mac's stop: explicitly joins 2026-11 at t1 < t2 (Mac never saw this row).
        let staleNov = try iphone.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-11", reminderLevel: .normal, now: t1
        )
        // Offline on Mac: explicitly stops the campaign at t2.
        try mac.wallet.stopTracking(offerId: offer.id, now: t2)
        let stoppedOfferSnapshot = try #require(try mac.offers.fetchOffer(id: offer.id))
        // Offline on iPhone after Mac's stop: explicitly joins 2027-01 at t3 > t2.
        let joinedJan = try iphone.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2027-01", reminderLevel: .normal, now: t3
        )
        let phoneOfferSnapshot = try #require(try iphone.offers.fetchOffer(id: offer.id))

        switch order {
        case .macFirst:
            try mac.syncBidirectionally(with: iphone, now: t4)
        case .phoneFirst:
            try iphone.syncBidirectionally(with: mac, now: t4)
        case .childBeforeParentThenStaleReplay:
            // Deliver iPhone's new 2027-01 child to Mac BEFORE iPhone's parent OfferRecord arrives.
            _ = try mac.sync.applyCloudKitBatch(
                CloudKitInboundBatch(participations: [try wireParticipation(joinedJan), try wireParticipation(staleNov)]),
                now: t4
            )
            // Even before iPhone's OfferRecord arrives, Mac must already be out of split-brain.
            let macOfferMid = try #require(try mac.offers.fetchOffer(id: offer.id))
            #expect(!CalendarPlanner.isCampaignExplicitlyStopped(macOfferMid))
            #expect(macOfferMid.trackedAt == t3)

            _ = try mac.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: [try wireOffer(phoneOfferSnapshot)]),
                now: t4
            )
            // Deliver Mac's stopped parent to iPhone BEFORE Mac's stopped 2026-12 child.
            _ = try iphone.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: [try wireOffer(stoppedOfferSnapshot)]),
                now: t4
            )
            try mac.syncBidirectionally(with: iphone, now: t4)
            // Replay stale pre-stop children and stale stopped parent on both replicas.
            let staleReplay = CloudKitInboundBatch(
                offers: [try wireOffer(stoppedOfferSnapshot)],
                participations: [try wireParticipation(initialDec), try wireParticipation(staleNov)]
            )
            _ = try mac.sync.applyCloudKitBatch(staleReplay, now: t4)
            _ = try iphone.sync.applyCloudKitBatch(staleReplay, now: t4)
        case .parentBeforeChildThenStaleReplay:
            _ = try mac.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: [try wireOffer(phoneOfferSnapshot)]),
                now: t4
            )
            _ = try mac.sync.applyCloudKitBatch(
                CloudKitInboundBatch(participations: [try wireParticipation(staleNov), try wireParticipation(joinedJan)]),
                now: t4
            )
            _ = try iphone.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: [try wireOffer(stoppedOfferSnapshot)]),
                now: t4
            )
            try iphone.syncBidirectionally(with: mac, now: t4)
            let staleReplay = CloudKitInboundBatch(
                offers: [try wireOffer(stoppedOfferSnapshot)],
                participations: [try wireParticipation(initialDec), try wireParticipation(staleNov)]
            )
            _ = try mac.sync.applyCloudKitBatch(staleReplay, now: t4)
            _ = try iphone.sync.applyCloudKitBatch(staleReplay, now: t4)
        }

        for replica in [mac, iphone] {
            let convergedOffer = try #require(try replica.offers.fetchOffer(id: offer.id))
            let pNov = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-11"))
            let pDec = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
            let pJan = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))

            #expect(!CalendarPlanner.isCampaignExplicitlyStopped(convergedOffer))
            #expect(convergedOffer.trackedAt == t3)

            // Only the chosen post-stop period (2027-01) is active; earlier periods remain stopped.
            #expect(!pNov.trackingEnabled && pNov.reminderLevel == .off)
            #expect(!pDec.trackingEnabled && pDec.reminderLevel == .off)
            #expect(pJan.trackingEnabled && pJan.reminderLevel == .normal)

            // Normal operations on 2027-01 succeed; earlier stopped periods stay inactive.
            let enrolled = try replica.wallet.confirmEnrollment(
                offerId: offer.id, periodKey: "2027-01", state: .enrolled, now: t5
            )
            #expect(enrolled.enrollmentState == .enrolled)
            let muted = try replica.wallet.setReminderLevel(
                offerId: offer.id, periodKey: "2027-01", level: .off, now: t5
            )
            #expect(muted.reminderLevel == .off)
            let snap = ProgressSnapshot(
                label: "Spent 100",
                value: ScaledQuantity(minorUnits: 10_000, unit: .cny),
                progressKind: .total,
                cutoffDate: CivilDate(year: 2027, month: 1, day: 5),
                origin: .manualIphone,
                createdAt: t5
            )
            let progressed = try replica.wallet.recordManualProgress(snap, basedOn: muted, now: t5)
            #expect(progressed.logs.count == 1)

            #expect(throws: WriteConflict.inactive) {
                try replica.wallet.setReminderLevel(offerId: offer.id, periodKey: "2026-12", level: .normal, now: t5)
            }
            #expect(throws: WriteConflict.inactive) {
                try replica.wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-11", state: .enrolled, now: t5)
            }
        }
    }

    @Test("#10: Exact timestamp tie between explicit stop and explicit join resolves in favor of stop", arguments: [true, false])
    func exactTieBetweenStopAndExplicitJoinResolvesToStop(childFirst: Bool) throws {
        let mac = try Replica()
        let iphone = try Replica()

        let offer = try mac.offers.insertOffer(makeOffer("offer-tie-\(childFirst)"))
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t0)
        try mac.syncBidirectionally(with: iphone, now: t0)

        // Concurrent edits at the EXACT SAME timestamp t2.
        try mac.wallet.stopTracking(offerId: offer.id, now: t2)
        let joinedJan = try iphone.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2027-01", reminderLevel: .normal, now: t2
        )
        _ = try iphone.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-tie", fireAt: "2027-01-15T02:00:00.000Z", timeZone: "Asia/Shanghai"),
            basedOn: joinedJan,
            now: t2
        )

        let phoneOffer = try #require(try iphone.offers.fetchOffer(id: offer.id))
        let phoneJan = try #require(try iphone.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
        let batches = childFirst
            ? [CloudKitInboundBatch(participations: [try wireParticipation(phoneJan)]), CloudKitInboundBatch(offers: [try wireOffer(phoneOffer)])]
            : [CloudKitInboundBatch(offers: [try wireOffer(phoneOffer)]), CloudKitInboundBatch(participations: [try wireParticipation(phoneJan)])]
        for batch in batches {
            _ = try mac.sync.applyCloudKitBatch(batch, now: t3)
        }
        try mac.syncBidirectionally(with: iphone, now: t3)

        for replica in [mac, iphone] {
            let convergedOffer = try #require(try replica.offers.fetchOffer(id: offer.id))
            let pDec = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
            let pJan = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
            #expect(CalendarPlanner.isCampaignExplicitlyStopped(convergedOffer))
            #expect(convergedOffer.trackedAt == nil)
            #expect(!pDec.trackingEnabled && pDec.reminderLevel == .off)
            #expect(!pJan.trackingEnabled && pJan.reminderLevel == .off)
            #expect(pJan.personalReminders.first?.deletedAt == t2)
        }

        // Also verify mergeServerRecordChanged tie resolution returns stopped offer and stops child.
        let conflictPeer = try Replica()
        let baseOffer = try conflictPeer.offers.insertOffer(makeOffer("offer-tie-conflict-\(childFirst)"))
        _ = try conflictPeer.wallet.enableTrackingAndReminders(offerId: baseOffer.id, periodKey: "2027-01", reminderLevel: .normal, now: t2)
        var serverStopped = try #require(try conflictPeer.offers.fetchOffer(id: baseOffer.id))
        serverStopped.applyCanonicalTrackingState(joinedAt: t0, stoppedAt: t2, autoTrackedAt: nil, autoTrackClearedAt: nil)
        let resolved = try conflictPeer.sync.mergeServerRecordChanged(.offer(serverStopped), now: t3)
        if case .offer(let mergedOffer) = resolved.output {
            #expect(CalendarPlanner.isCampaignExplicitlyStopped(mergedOffer))
            #expect(mergedOffer.trackedAt == nil)
        } else {
            Issue.record("Expected .offer output from mergeServerRecordChanged")
        }
        let stoppedChild = try #require(try conflictPeer.wallet.fetchParticipation(offerId: baseOffer.id, periodKey: "2027-01"))
        #expect(!stoppedChild.trackingEnabled && stoppedChild.reminderLevel == .off)

        // Sequential local stop then rejoin in the same clock tick remains strictly ordered (rejoin wins).
        let local = try Replica()
        let seqOffer = try local.offers.insertOffer(makeOffer("offer-seq-same-tick-\(childFirst)"))
        _ = try local.wallet.enableTrackingAndReminders(offerId: seqOffer.id, periodKey: "2026-12", now: t0)
        try local.wallet.stopTracking(offerId: seqOffer.id, now: t2)
        let rejoined = try local.wallet.enableTrackingAndReminders(offerId: seqOffer.id, periodKey: "2027-01", reminderLevel: .normal, now: t2)
        let afterRejoin = try #require(try local.offers.fetchOffer(id: seqOffer.id))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(afterRejoin))
        #expect(afterRejoin.trackedAt != nil)
        #expect(rejoined.trackingEnabled && rejoined.reminderLevel == .normal)
    }

    @Test("#10: Late automatic tracking never overrides explicit stop, while post-rejoin automatic tracking stays active")
    func automaticTrackingRespectsStopAndPostRejoinEpoch() throws {
        let mac = try Replica()
        let iphone = try Replica()

        let offer = try mac.offers.insertOffer(makeOffer("offer-auto-vs-stop"))
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        try mac.syncBidirectionally(with: iphone, now: t0)

        // Mac stops at t2; offline iPhone receives an official enrollment receipt at t3 > t2.
        try mac.wallet.stopTracking(offerId: offer.id, now: t2)
        let srcOffline = SourceRecord(
            id: "src-offline-auto", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-off-1",
            senderId: "95500", receivedAt: t3, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-01 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-01 enrollment confirmed")],
            createdAt: t3, updatedAt: t3
        )
        try iphone.sources.captureSource(srcOffline, now: t3)
        let factJan = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-01", period: "2027-01"
        )
        _ = try iphone.sources.commitFacts(
            [.init(fact: factJan, target: try #require(try iphone.offers.fetchOffer(id: offer.id)))],
            source: srcOffline, now: t3
        )

        try mac.syncBidirectionally(with: iphone, now: t4)

        for replica in [mac, iphone] {
            let o = try #require(try replica.offers.fetchOffer(id: offer.id))
            let pJan = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
            #expect(CalendarPlanner.isCampaignExplicitlyStopped(o))
            #expect(o.trackedAt == nil)
            #expect(pJan.enrollmentState == .enrolled)
            #expect(!pJan.trackingEnabled)
        }

        // Now Mac explicitly rejoins 2027-02 at t5, and a subsequent official receipt for 2027-03 arrives at t6 > t5.
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2027-02", reminderLevel: .normal, now: t5)
        let srcPostRejoin = SourceRecord(
            id: "src-post-rejoin", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-post-1",
            senderId: "95500", receivedAt: t6, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-03 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-03 enrollment confirmed")],
            createdAt: t6, updatedAt: t6
        )
        try mac.sources.captureSource(srcPostRejoin, now: t6)
        let factMar = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-03", period: "2027-03"
        )
        _ = try mac.sources.commitFacts(
            [.init(fact: factMar, target: try #require(try mac.offers.fetchOffer(id: offer.id)))],
            source: srcPostRejoin, now: t6
        )
        try mac.syncBidirectionally(with: iphone, now: t6)

        for replica in [mac, iphone] {
            let o = try #require(try replica.offers.fetchOffer(id: offer.id))
            let pDec = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
            let pJan = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
            let pFeb = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-02"))
            let pMar = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-03"))
            #expect(!CalendarPlanner.isCampaignExplicitlyStopped(o))
            #expect(o.trackedAt == t5)
            #expect(!pDec.trackingEnabled)
            #expect(!pJan.trackingEnabled)
            #expect(pFeb.trackingEnabled && pFeb.reminderLevel == .normal)
            #expect(pMar.trackingEnabled && pMar.enrollmentState == .enrolled)
        }
    }

    // MARK: - #16: Undo Pending Enrollment Restores Untracked State Locally and Across Sync

    @Test("#16: Undoing automatic enrollment tracking restores untracked state (not stopped) across sync and re-confirmation")
    func undoPendingEnrollmentRestoresUntrackedAcrossSyncAndAllowsReconfirmAndFutureReceipts() throws {
        let mac = try Replica()
        let iphone = try Replica()

        let offer = try mac.offers.insertOffer(makeOffer("offer-16-undo"))
        try mac.syncBidirectionally(with: iphone, now: t0)

        // Ambiguous enrollment SMS without explicit period -> queued for Mac review.
        let src1 = SourceRecord(
            id: "src-ambig-16", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-16-1",
            senderId: "95500", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try mac.sources.captureSource(src1, now: t1)
        let ambigFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled in Monthly Spend Challenge"
        )
        let savedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let queued = try mac.sources.commitFacts([.init(fact: ambigFact, target: savedOffer)], source: src1, now: t1)
        #expect(queued.queued == 1)
        let pending = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)

        // Confirm on 2026-12 -> auto-tracks, then sync to iPhone BEFORE undo so iPhone observes tracked state.
        let undo1 = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id, pending: pending, offer: savedOffer, periodKey: "2026-12", now: t1
        )
        let staleConfirmedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let staleConfirmedPart = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(staleConfirmedOffer.trackedAt != nil && staleConfirmedPart.trackingEnabled)
        try mac.syncBidirectionally(with: iphone, now: t1)

        // Undo on Mac -> locally removes source attribution and reverts tracking without explicit stop.
        try mac.sources.undoPendingEnrollment(undo1, now: t2)
        let macImmediatelyAfterUndo = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(macImmediatelyAfterUndo.sourceIds.isEmpty)

        // Sync undo to iPhone (which already saw the pre-undo tracked state) + replay stale confirmed snapshots.
        try mac.syncBidirectionally(with: iphone, now: t2)
        _ = try iphone.sync.applyCloudKitBatch(
            CloudKitInboundBatch(
                offers: [try wireOffer(staleConfirmedOffer)],
                participations: [try wireParticipation(staleConfirmedPart)]
            ),
            now: t2
        )

        for replica in [mac, iphone] {
            let afterUndoOffer = try #require(try replica.offers.fetchOffer(id: offer.id))
            let afterUndoPart = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
            #expect(afterUndoOffer.trackedAt == nil)
            #expect(!CalendarPlanner.isCampaignExplicitlyStopped(afterUndoOffer))
            #expect(afterUndoOffer.userFieldTimestamps["tracked_at"] == nil)
            #expect(afterUndoPart.sourceIds.isEmpty)
            #expect(!afterUndoPart.trackingEnabled)
            #expect(afterUndoPart.enrollmentState == .notEnrolled)
            #expect(afterUndoPart.userFieldTimestamps["tracking_enabled"] == nil)
        }

        // Re-confirm on the SAME period (2026-12) -> auto-tracks again!
        let restored1 = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let backDec = try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12")
        let undo2 = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id,
            pending: restored1,
            offer: try #require(try mac.offers.fetchOffer(id: offer.id)),
            periodKey: "2026-12",
            basedOn: backDec,
            now: t3
        )
        let reconfirmedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let reconfirmedDec = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(reconfirmedOffer.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(reconfirmedOffer))
        #expect(reconfirmedDec.trackingEnabled && reconfirmedDec.enrollmentState == .enrolled)
        #expect(reconfirmedDec.sourceIds == [src1.id])

        // Undo again, then re-confirm on a DIFFERENT period (2027-01) -> auto-tracks 2027-01!
        try mac.sources.undoPendingEnrollment(undo2, now: t4)
        let restored2 = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id,
            pending: restored2,
            offer: try #require(try mac.offers.fetchOffer(id: offer.id)),
            periodKey: "2027-01",
            now: t5
        )
        let pJan = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
        #expect(pJan.trackingEnabled && pJan.enrollmentState == .enrolled)
        #expect(try #require(try mac.offers.fetchOffer(id: offer.id)).trackedAt != nil)

        // New unambiguous official receipt for 2027-02 also auto-tracks cleanly.
        let src2 = SourceRecord(
            id: "src-clear-16", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-16-2",
            senderId: "95500", receivedAt: t6, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-02 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-02 enrollment confirmed")],
            createdAt: t6, updatedAt: t6
        )
        try mac.sources.captureSource(src2, now: t6)
        let clearFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-02", period: "2027-02"
        )
        _ = try mac.sources.commitFacts(
            [.init(fact: clearFact, target: try #require(try mac.offers.fetchOffer(id: offer.id)))],
            source: src2, now: t6
        )
        let pFeb = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-02"))
        #expect(pFeb.enrollmentState == .enrolled && pFeb.trackingEnabled)

        // Sync to iPhone: manual confirmEnrollment on 2026-12 succeeds (never poisoned as inactive/stopped).
        try mac.syncBidirectionally(with: iphone, now: t6)
        for replica in [mac, iphone] {
            let enrolledDec = try replica.wallet.confirmEnrollment(
                offerId: offer.id, periodKey: "2026-12", state: .enrolled, now: t6
            )
            #expect(enrolledDec.enrollmentState == .enrolled && enrolledDec.trackingEnabled)
        }
    }

    @Test("#16: Undo preserves explicit stop, concurrent explicit join, and manual OfferRepository merge compatibility")
    func undoPreservesExplicitStopExplicitJoinAndManualOfferMerge() throws {
        // 1) Confirm + undo on a truly stopped offer preserves explicit stop.
        let r1 = try Replica()
        let stoppedOffer = try r1.offers.insertOffer(makeOffer("offer-stopped-undo"))
        _ = try r1.wallet.enableTrackingAndReminders(offerId: stoppedOffer.id, periodKey: "2026-11", now: t0)
        try r1.wallet.stopTracking(offerId: stoppedOffer.id, now: t1)
        let src = SourceRecord(
            id: "src-stop-1", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-stop-1",
            senderId: "95500", receivedAt: t2, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t2, updatedAt: t2
        )
        try r1.sources.captureSource(src, now: t2)
        let fact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled"
        )
        let currentStopped = try #require(try r1.offers.fetchOffer(id: stoppedOffer.id))
        _ = try r1.sources.commitFacts([.init(fact: fact, target: currentStopped)], source: src, now: t2)
        let pendingStopped = try #require(try r1.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undoStopped = try r1.sources.confirmPendingEnrollment(
            sourceId: src.id, pending: pendingStopped, offer: currentStopped, periodKey: "2026-12", now: t2
        )
        let partWhileStopped = try #require(try r1.wallet.fetchParticipation(offerId: stoppedOffer.id, periodKey: "2026-12"))
        #expect(!partWhileStopped.trackingEnabled && partWhileStopped.enrollmentState == .enrolled)
        try r1.sources.undoPendingEnrollment(undoStopped, now: t3)
        let stillStopped = try #require(try r1.offers.fetchOffer(id: stoppedOffer.id))
        #expect(CalendarPlanner.isCampaignExplicitlyStopped(stillStopped))
        #expect(stillStopped.trackedAt == nil)

        // 2) Concurrent offline undo on Mac vs explicit join on iPhone -> explicit join wins.
        let mac = try Replica()
        let iphone = try Replica()
        let offer2 = try mac.offers.insertOffer(makeOffer("offer-undo-vs-join"))
        try mac.syncBidirectionally(with: iphone, now: t0)
        let src2 = SourceRecord(
            id: "src-uvj", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-uvj",
            senderId: "95500", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try mac.sources.captureSource(src2, now: t1)
        _ = try mac.sources.commitFacts(
            [.init(fact: fact, target: try #require(try mac.offers.fetchOffer(id: offer2.id)))],
            source: src2, now: t1
        )
        let pending2 = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undo2 = try mac.sources.confirmPendingEnrollment(
            sourceId: src2.id,
            pending: pending2,
            offer: try #require(try mac.offers.fetchOffer(id: offer2.id)),
            periodKey: "2026-12",
            now: t1
        )
        try mac.syncBidirectionally(with: iphone, now: t1)

        // Offline: iPhone explicitly joins 2027-01 at t2, while Mac undoes 2026-12 at t3.
        _ = try iphone.wallet.enableTrackingAndReminders(offerId: offer2.id, periodKey: "2027-01", reminderLevel: .normal, now: t2)
        try mac.sources.undoPendingEnrollment(undo2, now: t3)
        try mac.syncBidirectionally(with: iphone, now: t4)

        for replica in [mac, iphone] {
            let o = try #require(try replica.offers.fetchOffer(id: offer2.id))
            let pDec = try #require(try replica.wallet.fetchParticipation(offerId: offer2.id, periodKey: "2026-12"))
            let pJan = try #require(try replica.wallet.fetchParticipation(offerId: offer2.id, periodKey: "2027-01"))
            #expect(!CalendarPlanner.isCampaignExplicitlyStopped(o))
            #expect(o.trackedAt == t2)
            #expect(!pDec.trackingEnabled)
            #expect(pJan.trackingEnabled && pJan.reminderLevel == .normal)
        }

        // 3) Manual OfferRepository.mergeOffers treats an undone offer as untracked (no bogus tracked_at conflict).
        let mergeHost = try Replica()
        let undoneOffer = try mergeHost.offers.insertOffer(makeOffer("offer-merge-undone"))
        let activeOffer = try mergeHost.offers.insertOffer(makeOffer("offer-merge-active"))
        _ = try mergeHost.wallet.enableTrackingAndReminders(offerId: activeOffer.id, periodKey: "2026-12", now: t0)
        let src3 = SourceRecord(
            id: "src-merge-undo", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-mu",
            senderId: "95500", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try mergeHost.sources.captureSource(src3, now: t1)
        _ = try mergeHost.sources.commitFacts(
            [.init(fact: fact, target: try #require(try mergeHost.offers.fetchOffer(id: undoneOffer.id)))],
            source: src3, now: t1
        )
        let pending3 = try #require(try mergeHost.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undo3 = try mergeHost.sources.confirmPendingEnrollment(
            sourceId: src3.id,
            pending: pending3,
            offer: try #require(try mergeHost.offers.fetchOffer(id: undoneOffer.id)),
            periodKey: "2026-12",
            now: t1
        )
        try mergeHost.sources.undoPendingEnrollment(undo3, now: t2)

        let merged = try mergeHost.offers.mergeOffers(sourceOfferId: activeOffer.id, into: undoneOffer.id, now: t3)
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(merged))
        #expect(merged.trackedAt != nil)
    }

    // MARK: - Review #16-#19: Resume Boundary, Merge/Split Tracking Intent, Post-Fire Personal Reminder

    @Test("Adding a later period preserves campaign resume boundary and post-resume reminders across sync")
    func laterExplicitPeriodJoinPreservesResumeBoundaryAndReminders() throws {
        let mac = try Replica()
        let iphone = try Replica()
        let offer = try mac.offers.insertOffer(makeOffer("offer-rev16"))

        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-03", now: "2026-03-05T10:00:00Z")
        try mac.wallet.stopTracking(offerId: offer.id, now: "2026-03-10T10:00:00Z")
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T10:00:00Z")

        var pMay = try mac.wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-05", state: .enrolled, now: "2026-05-02T10:00:00Z")
        pMay = try mac.wallet.setReminderLevel(offerId: offer.id, periodKey: "2026-05", level: .normal, now: "2026-05-02T10:01:00Z")
        _ = try mac.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-may", fireAt: "2026-05-20T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "May check"),
            basedOn: pMay,
            now: "2026-05-02T10:02:00Z"
        )
        try mac.syncBidirectionally(with: iphone, now: "2026-05-02T10:05:00Z")

        // Appending June must not move the April resume boundary forward.
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-06", now: "2026-05-03T10:00:00Z")
        let afterJune = try #require(try mac.offers.fetchOffer(id: offer.id))
        #expect(afterJune.effectiveTrackingJoinedAt == "2026-04-01T10:00:00Z")

        _ = try mac.sync.applyCloudKitBatch(CloudKitInboundBatch(offers: [try wireOffer(afterJune)]), now: "2026-05-03T10:05:00Z")
        try mac.syncBidirectionally(with: iphone, now: "2026-05-03T10:06:00Z")

        for replica in [mac, iphone] {
            let pMar = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-03"))
            let pMayAfter = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-05"))
            let pJunAfter = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-06"))
            let prAfter = try #require(pMayAfter.personalReminders.first(where: { $0.id == "pr-may" }))
            #expect(!pMar.trackingEnabled)
            #expect(pMayAfter.trackingEnabled && pMayAfter.reminderLevel == .normal)
            #expect(prAfter.isActive && prAfter.deletedAt == nil)
            #expect(pJunAfter.trackingEnabled && pJunAfter.userFieldTimestamps["explicit_join"] == "2026-05-03T10:00:00Z")
        }

        // An intermediate offline stop between May and June still stops May while June's later join resumes.
        var midStop = try #require(try mac.offers.fetchOffer(id: offer.id))
        midStop.applyCanonicalTrackingState(
            joinedAt: midStop.effectiveTrackingJoinedAt,
            stoppedAt: "2026-05-02T12:00:00Z",
            autoTrackedAt: nil,
            autoTrackClearedAt: nil
        )
        _ = try mac.sync.applyCloudKitBatch(CloudKitInboundBatch(offers: [try wireOffer(midStop)]), now: "2026-05-03T10:10:00Z")
        let stoppedMay = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-05"))
        let survivingJun = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-06"))
        let resumedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(resumedOffer))
        #expect(!stoppedMay.trackingEnabled && stoppedMay.personalReminders.first?.deletedAt == "2026-05-02T12:00:00Z")
        #expect(survivingJun.trackingEnabled)
    }

    @Test("Manual merge preserves migrated active periods over historic target stop and cleans up reminders on stop choice")
    func mergeOffersReconcilesActiveMigrationAndStopCleanup() throws {
        // 1) Both active; target A had a historic stop newer than absorbed B's join.
        let r1 = try Replica()
        let offerA = try r1.offers.insertOffer(makeOffer("offer-rev17-A"))
        let offerB = try r1.offers.insertOffer(makeOffer("offer-rev17-B"))
        _ = try r1.wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-03", now: "2026-03-01T10:00:00Z")
        try r1.wallet.stopTracking(offerId: offerA.id, now: "2026-03-10T10:00:00Z")
        _ = try r1.wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T10:00:00Z")

        var pB = try r1.wallet.enableTrackingAndReminders(offerId: offerB.id, periodKey: "2026-05", reminderLevel: .normal, now: "2026-03-05T10:00:00Z")
        _ = try r1.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-b-may", fireAt: "2026-05-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            basedOn: pB,
            now: "2026-03-05T10:05:00Z"
        )

        let mergedA = try r1.offers.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: "2026-04-05T10:00:00Z")
        _ = try r1.sync.applyCloudKitBatch(CloudKitInboundBatch(offers: [try wireOffer(mergedA)]), now: "2026-04-05T10:05:00Z")
        let movedMay = try #require(try r1.wallet.fetchParticipation(offerId: offerA.id, periodKey: "2026-05"))
        let prB = try #require(movedMay.personalReminders.first(where: { $0.id == "pr-b-may" }))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(mergedA))
        #expect(movedMay.trackingEnabled && movedMay.reminderLevel == .normal)
        #expect(prB.isActive && prB.deletedAt == nil)

        // 2) Choosing stopped target clears migrated personal reminders and stamps tracking clocks via the unified rule.
        let r2 = try Replica()
        let stoppedA = try r2.offers.insertOffer(makeOffer("offer-rev17-stop-A"))
        let activeB = try r2.offers.insertOffer(makeOffer("offer-rev17-stop-B"))
        _ = try r2.wallet.enableTrackingAndReminders(offerId: stoppedA.id, periodKey: "2026-04", now: "2026-04-01T10:00:00Z")
        try r2.wallet.stopTracking(offerId: stoppedA.id, now: "2026-04-02T10:00:00Z")
        pB = try r2.wallet.enableTrackingAndReminders(offerId: activeB.id, periodKey: "2026-05", reminderLevel: .normal, now: "2026-04-03T10:00:00Z")
        _ = try r2.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-b-stop", fireAt: "2026-05-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            basedOn: pB,
            now: "2026-04-03T10:05:00Z"
        )

        let mergedStop = try r2.offers.mergeOffers(
            sourceOfferId: activeB.id,
            into: stoppedA.id,
            resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepTarget]),
            now: "2026-04-04T10:00:00Z"
        )
        let movedStopped = try #require(try r2.wallet.fetchParticipation(offerId: stoppedA.id, periodKey: "2026-05"))
        let prStopped = try #require(movedStopped.personalReminders.first(where: { $0.id == "pr-b-stop" }))
        #expect(CalendarPlanner.isCampaignExplicitlyStopped(mergedStop))
        #expect(!movedStopped.trackingEnabled && movedStopped.reminderLevel == .off)
        #expect(!prStopped.isActive && prStopped.deletedAt == "2026-04-04T10:00:00Z")
        #expect(movedStopped.userFieldTimestamps["tracking_enabled"] == "2026-04-04T10:00:00Z")
    }

    @Test("Splitting out an auto-tracked enrollment migrates auto tracking without explicit lock and clears orphan")
    func splitEvidenceSeparatesAutoTrackingFromExplicitDecisions() throws {
        let host = try Replica()
        let baseOffer = OfferRecord(
            id: "offer-rev18",
            issuer: "CMB",
            title: "Merged Promo",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            evidence: [
                OfferEvidence(sourceId: "src-18-a", kind: .official, note: "CMB promo", observedAt: t0),
                OfferEvidence(sourceId: "src-18-b", kind: .official, note: "BOC promo", observedAt: t1),
            ],
            sourceIds: ["src-18-a", "src-18-b"],
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        )
        _ = try host.offers.insertOffer(baseOffer)
        let srcB = SourceRecord(
            id: "src-18-b", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-18-b",
            senderId: "95566", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Merged Promo 2026-12 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95566", text: "Merged Promo 2026-12 enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try host.sources.captureSource(srcB, now: t1)
        let enrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "BOC", campaignName: "Merged Promo", summary: "Enrolled 2026-12", period: "2026-12"
        )
        _ = try host.sources.commitFacts(
            [.init(fact: enrollFact, target: try #require(try host.offers.fetchOffer(id: baseOffer.id)))],
            source: srcB,
            now: t1
        )
        let preSplit = try #require(try host.offers.fetchOffer(id: baseOffer.id))
        #expect(preSplit.trackedAt != nil && preSplit.userFieldTimestamps["tracked_at"] == nil)

        let (remaining, splitOff) = try host.offers.splitEvidence(
            from: baseOffer.id,
            sourceIds: ["src-18-b"],
            newTitle: "BOC Promo",
            now: t2
        )
        #expect(remaining.trackedAt == nil)
        #expect(remaining.userFieldTimestamps["tracked_at"] == nil)
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(remaining))
        #expect(splitOff.trackedAt != nil)
        #expect(splitOff.userFieldTimestamps["auto_tracked_at"] != nil)
        #expect(splitOff.userFieldTimestamps["tracked_at"] == nil)

        // Replaying the stale pre-split snapshot must not resurrect the orphan auto-track on remaining.
        _ = try host.sync.applyCloudKitBatch(CloudKitInboundBatch(offers: [try wireOffer(preSplit)]), now: t3)
        let remainingAfterReplay = try #require(try host.offers.fetchOffer(id: remaining.id))
        #expect(remainingAfterReplay.trackedAt == nil && !CalendarPlanner.isCampaignExplicitlyStopped(remainingAfterReplay))
    }

    @Test("Personal reminder can be acted on and undone after firing until its actual target deadline")
    func personalReminderActionAndUndoAllowedAfterFireUntilDeadline() throws {
        let host = try Replica()
        let offer = try host.offers.insertOffer(OfferRecord(
            id: "offer-rev19",
            issuer: "CMB",
            title: "April Enrollment",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            deadline: "2026-04-30",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-04-20"),
            publishedAt: "2026-04-01T00:00:00Z",
            createdAt: "2026-04-01T00:00:00Z",
            aiUpdatedAt: "2026-04-01T00:00:00Z"
        ))
        var part = try host.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", now: "2026-04-01T08:00:00Z")
        part = try host.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-enroll", fireAt: "2026-04-10T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "Enroll"),
            basedOn: part,
            now: "2026-04-01T08:05:00Z"
        )
        part = try host.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-memo", fireAt: "2026-04-10T08:30:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "Spend check", target: .independentMemo),
            basedOn: part,
            now: "2026-04-01T08:06:00Z"
        )

        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let beforeFirePlanned = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: UserProfileRecord(), device: .iphone, syncEnabled: true,
            now: try #require(ISO8601Timestamp.date(from: "2026-04-10T08:00:00+08:00")),
            localTimeZone: shanghai
        )
        #expect(beforeFirePlanned.count == 2)
        let afterFirePlanned = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: UserProfileRecord(), device: .iphone, syncEnabled: true,
            now: try #require(ISO8601Timestamp.date(from: "2026-04-10T09:05:00+08:00")),
            localTimeZone: shanghai
        )
        #expect(afterFirePlanned.isEmpty)

        let enrollPR = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-04", kind: .personalReminder, slotKey: "pr-enroll")
        let memoPR = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-04", kind: .personalReminder, slotKey: "pr-memo")

        // After 09:00 fire, before 2026-04-20 enrollment deadline: complete, undo, and re-complete all succeed.
        let completedAfterFire = try host.wallet.changeOccurrence(enrollPR, to: .enrolled, basedOn: part, now: "2026-04-10T09:05:00+08:00")
        #expect(completedAfterFire.occurrenceState(for: enrollPR)?.status == .enrolled)
        let undoneAfterFire = try host.wallet.changeOccurrence(enrollPR, to: .notEnrolled, basedOn: completedAfterFire, now: "2026-04-10T09:06:00+08:00")
        #expect(undoneAfterFire.occurrenceState(for: enrollPR)?.status == .notEnrolled)

        // After 2026-04-20 enrollment deadline (still before 04-30 offer deadline): bound reminder is rejected,
        // while independent memo remains actionable until 04-30 ends and is rejected on 05-01.
        #expect(throws: WriteConflict.stale(enrollPR.stateKey)) {
            try host.wallet.changeOccurrence(enrollPR, to: .enrolled, basedOn: undoneAfterFire, now: "2026-04-21T00:00:00+08:00")
        }
        let memoDone = try host.wallet.changeOccurrence(memoPR, to: .skipped, basedOn: undoneAfterFire, now: "2026-04-21T00:00:00+08:00")
        #expect(memoDone.occurrenceState(for: memoPR)?.status == .skipped)
        #expect(throws: WriteConflict.stale(memoPR.stateKey)) {
            try host.wallet.changeOccurrence(memoPR, to: .notEnrolled, basedOn: memoDone, now: "2026-05-01T00:00:00+08:00")
        }
    }

    // MARK: - Audit #18: Out-of-order & Concurrent Rejoin Tracking Convergence

    @Test("Audit #18: Out-of-order post-rejoin confirmation and concurrent rejoin converge without forging a stop")
    func outOfOrderAndConcurrentRejoinConvergeWithoutForgedStop() throws {
        let a0 = "2026-04-01T08:00:00Z"
        let a1 = "2026-04-01T10:00:00Z"
        let a2 = "2026-04-02T10:00:00Z"
        let a3 = "2026-04-03T10:00:00Z"
        let a4 = "2026-04-04T10:00:00Z"

        func runScenario(outOfOrder: Bool, concurrentRejoin: Bool, duplicateStale: Bool) throws {
            let mac = try Replica()
            let iphone = try Replica()
            let offer = try mac.offers.insertOffer(makeOffer("offer-18-\(outOfOrder)-\(concurrentRejoin)-\(duplicateStale)"))
            _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", reminderLevel: .normal, now: a0)
            try mac.wallet.stopTracking(offerId: offer.id, now: a1)

            let initOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
            let initParts = try mac.wallet.fetchParticipations(offerId: offer.id)
            _ = try iphone.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: [try wireOffer(initOffer)], participations: try initParts.map(wireParticipation)),
                now: a1
            )

            _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", reminderLevel: .normal, now: a2)
            let pMay = try mac.wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-05", state: .enrolled, now: a3)
            let macOfferT2 = try #require(try mac.offers.fetchOffer(id: offer.id))
            let pAprT2 = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-04"))

            if concurrentRejoin {
                _ = try iphone.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-06", reminderLevel: .normal, now: a4)
            }

            if outOfOrder {
                let b1Offers = concurrentRejoin ? [try wireOffer(macOfferT2)] : []
                _ = try iphone.sync.applyCloudKitBatch(
                    CloudKitInboundBatch(offers: b1Offers, participations: [try wireParticipation(pMay)]),
                    now: "2026-04-05T00:00:00Z"
                )
                if duplicateStale {
                    _ = try iphone.sync.applyCloudKitBatch(
                        CloudKitInboundBatch(offers: [try wireOffer(initOffer)], participations: [try wireParticipation(pMay)]),
                        now: "2026-04-05T00:00:30Z"
                    )
                }
                _ = try iphone.sync.applyCloudKitBatch(
                    CloudKitInboundBatch(offers: [try wireOffer(macOfferT2)], participations: [try wireParticipation(pAprT2)]),
                    now: "2026-04-05T00:01:00Z"
                )
            } else {
                _ = try iphone.sync.applyCloudKitBatch(
                    CloudKitInboundBatch(offers: [try wireOffer(macOfferT2)], participations: [try wireParticipation(pAprT2), try wireParticipation(pMay)]),
                    now: "2026-04-05T00:00:00Z"
                )
            }

            let iosDirty = try iphone.sync.fetchDirtyRecords()
            _ = try mac.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: iosDirty.offers, participations: iosDirty.participations),
                now: "2026-04-05T00:02:00Z"
            )
            let macDirty = try mac.sync.fetchDirtyRecords()
            _ = try iphone.sync.applyCloudKitBatch(
                CloudKitInboundBatch(offers: macDirty.offers, participations: macDirty.participations),
                now: "2026-04-05T00:03:00Z"
            )

            for replica in [mac, iphone] {
                let off = try #require(try replica.offers.fetchOffer(id: offer.id))
                let apr = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-04"))
                let may = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-05"))
                #expect(off.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(off))
                #expect(apr.trackingEnabled && apr.reminderLevel == .normal)
                #expect(may.trackingEnabled && may.enrollmentState == .enrolled)
                if concurrentRejoin {
                    let jun = try #require(try replica.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-06"))
                    #expect(jun.trackingEnabled && jun.reminderLevel == .normal)
                }
            }
        }

        try runScenario(outOfOrder: false, concurrentRejoin: false, duplicateStale: false)
        try runScenario(outOfOrder: true, concurrentRejoin: false, duplicateStale: false)
        try runScenario(outOfOrder: true, concurrentRejoin: true, duplicateStale: false)
        try runScenario(outOfOrder: true, concurrentRejoin: true, duplicateStale: true)

        // Legacy/incomplete pMay (no campaign_join_at) arriving before parent offer still converges when parent arrives.
        let macLegacy = try Replica()
        let iosLegacy = try Replica()
        let legOffer = try macLegacy.offers.insertOffer(makeOffer("offer-18-legacy"))
        _ = try macLegacy.wallet.enableTrackingAndReminders(offerId: legOffer.id, periodKey: "2026-04", reminderLevel: .normal, now: a0)
        try macLegacy.wallet.stopTracking(offerId: legOffer.id, now: a1)
        _ = try iosLegacy.sync.applyCloudKitBatch(
            CloudKitInboundBatch(
                offers: [try wireOffer(try #require(try macLegacy.offers.fetchOffer(id: legOffer.id)))],
                participations: try macLegacy.wallet.fetchParticipations(offerId: legOffer.id).map(wireParticipation)
            ),
            now: a1
        )
        _ = try macLegacy.wallet.enableTrackingAndReminders(offerId: legOffer.id, periodKey: "2026-04", reminderLevel: .normal, now: a2)
        var legacyMay = try macLegacy.wallet.confirmEnrollment(offerId: legOffer.id, periodKey: "2026-05", state: .enrolled, now: a3)
        var strippedTS = legacyMay.userFieldTimestamps
        strippedTS.removeValue(forKey: "campaign_join_at")
        legacyMay.userFieldTimestamps = strippedTS
        _ = try iosLegacy.sync.applyCloudKitBatch(
            CloudKitInboundBatch(participations: [try wireParticipation(legacyMay)]),
            now: "2026-04-05T00:00:00Z"
        )
        _ = try iosLegacy.sync.applyCloudKitBatch(
            CloudKitInboundBatch(
                offers: [try wireOffer(try #require(try macLegacy.offers.fetchOffer(id: legOffer.id)))],
                participations: [try wireParticipation(try #require(try macLegacy.wallet.fetchParticipation(offerId: legOffer.id, periodKey: "2026-04")))]
            ),
            now: "2026-04-05T00:01:00Z"
        )
        let legDirty = try iosLegacy.sync.fetchDirtyRecords()
        _ = try macLegacy.sync.applyCloudKitBatch(CloudKitInboundBatch(offers: legDirty.offers, participations: legDirty.participations), now: "2026-04-05T00:02:00Z")
        #expect(try #require(try macLegacy.wallet.fetchParticipation(offerId: legOffer.id, periodKey: "2026-05")).trackingEnabled)
        #expect(try #require(try iosLegacy.wallet.fetchParticipation(offerId: legOffer.id, periodKey: "2026-05")).trackingEnabled)

        // Real stop priority boundary: pre-stop offline confirmEnrollment under pre-stop epoch (t0 < t1 < t3) stays stopped.
        let macStop = try Replica()
        let iosStop = try Replica()
        let stopOffer = try macStop.offers.insertOffer(makeOffer("offer-18-stop-wins"))
        _ = try macStop.wallet.enableTrackingAndReminders(offerId: stopOffer.id, periodKey: "2026-04", reminderLevel: .normal, now: a0)
        try macStop.syncBidirectionally(with: iosStop, now: a0)
        try macStop.wallet.stopTracking(offerId: stopOffer.id, now: a1)
        _ = try iosStop.wallet.confirmEnrollment(offerId: stopOffer.id, periodKey: "2026-05", state: .enrolled, now: a3)
        try macStop.syncBidirectionally(with: iosStop, now: a4)
        for replica in [macStop, iosStop] {
            let off = try #require(try replica.offers.fetchOffer(id: stopOffer.id))
            let may = try #require(try replica.wallet.fetchParticipation(offerId: stopOffer.id, periodKey: "2026-05"))
            #expect(CalendarPlanner.isCampaignExplicitlyStopped(off))
            #expect(!may.trackingEnabled)
        }
    }

    // MARK: - Audit #19: Explicit Merge Tracking & Reminder Decisions

    @Test("Audit #19: mergeOffers honors explicit tracking choices and preserves active periods and reminders across collisions")
    func mergeOffersHonorsExplicitTrackingAndReminderChoicesAcrossCollisions() throws {
        let a1 = "2026-04-01T10:00:00Z"
        let a2 = "2026-04-02T10:00:00Z"
        let a3 = "2026-04-03T10:00:00Z"
        let a5 = "2026-04-05T10:00:00Z"
        let aMerge = "2026-04-06T10:00:00Z"

        // 1) A tracked(.mustGrab)@t1 < B stopped@t5, keepTarget -> target active + mustGrab + personal reminder survive.
        do {
            let r = try Replica()
            _ = try r.offers.insertOffer(makeOffer("m19-a1"))
            _ = try r.offers.insertOffer(makeOffer("m19-b1"))
            let pA = try r.wallet.enableTrackingAndReminders(offerId: "m19-a1", periodKey: "2026-04", reminderLevel: .mustGrab, now: a1)
            _ = try r.wallet.savePersonalReminder(
                PersonalReminderTime(id: "pr-a1", fireAt: "2026-04-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
                basedOn: pA,
                now: a1
            )
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b1", periodKey: "2026-04", reminderLevel: .normal, now: a2)
            try r.wallet.stopTracking(offerId: "m19-b1", now: a5)

            let merged = try r.offers.mergeOffers(
                sourceOfferId: "m19-b1",
                into: "m19-a1",
                resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepTarget]),
                now: aMerge
            )
            let p = try #require(try r.wallet.fetchParticipation(offerId: "m19-a1", periodKey: "2026-04"))
            #expect(merged.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(merged))
            #expect(p.trackingEnabled && p.reminderLevel == .mustGrab)
            #expect(p.personalReminders.first { $0.id == "pr-a1" }?.isActive == true)
        }

        // 2) A stopped@t5 > B tracked(.normal)@t1, keepAbsorbed -> absorbed active + normal + personal reminder survive and sync cleanly.
        do {
            let mac = try Replica()
            let iphone = try Replica()
            _ = try mac.offers.insertOffer(makeOffer("m19-a2"))
            _ = try mac.offers.insertOffer(makeOffer("m19-b2"))
            let pB = try mac.wallet.enableTrackingAndReminders(offerId: "m19-b2", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            _ = try mac.wallet.savePersonalReminder(
                PersonalReminderTime(id: "pr-b2", fireAt: "2026-04-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
                basedOn: pB,
                now: a1
            )
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a2", periodKey: "2026-04", reminderLevel: .normal, now: a2)
            try mac.wallet.stopTracking(offerId: "m19-a2", now: a5)
            try mac.syncBidirectionally(with: iphone, now: a5)

            let merged = try mac.offers.mergeOffers(
                sourceOfferId: "m19-b2",
                into: "m19-a2",
                resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepAbsorbed]),
                now: aMerge
            )
            #expect(merged.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(merged))
            try mac.syncBidirectionally(with: iphone, now: aMerge)

            for replica in [mac, iphone] {
                let off = try #require(try replica.offers.fetchOffer(id: "m19-a2"))
                let p = try #require(try replica.wallet.fetchParticipation(offerId: "m19-a2", periodKey: "2026-04"))
                #expect(off.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(off))
                #expect(p.trackingEnabled && p.reminderLevel == .normal)
                #expect(p.personalReminders.first { $0.id == "pr-b2" }?.isActive == true)
            }
        }

        // 3) No offer conflict (both tracked): B historically stopped Apr@t2 then rejoined May@t3; A tracks Apr@t1.
        do {
            let r = try Replica()
            _ = try r.offers.insertOffer(makeOffer("m19-a3"))
            _ = try r.offers.insertOffer(makeOffer("m19-b3"))
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-a3", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b3", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            try r.wallet.stopTracking(offerId: "m19-b3", now: a2)
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b3", periodKey: "2026-05", reminderLevel: .normal, now: a3)

            let merged = try r.offers.mergeOffers(sourceOfferId: "m19-b3", into: "m19-a3", resolution: nil, now: aMerge)
            let pApr = try #require(try r.wallet.fetchParticipation(offerId: "m19-a3", periodKey: "2026-04"))
            let pMay = try #require(try r.wallet.fetchParticipation(offerId: "m19-a3", periodKey: "2026-05"))
            #expect(merged.trackedAt != nil)
            #expect(pApr.trackingEnabled && pApr.reminderLevel == .normal)
            #expect(pMay.trackingEnabled && pMay.reminderLevel == .normal)
        }

        // 4) Symmetric no offer conflict: A historically stopped Apr@t2 then rejoined May@t3; B tracks Apr@t1(.mustGrab).
        do {
            let mac = try Replica()
            let iphone = try Replica()
            _ = try mac.offers.insertOffer(makeOffer("m19-a4"))
            _ = try mac.offers.insertOffer(makeOffer("m19-b4"))
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-b4", periodKey: "2026-04", reminderLevel: .mustGrab, now: a1)
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a4", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            try mac.wallet.stopTracking(offerId: "m19-a4", now: a2)
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a4", periodKey: "2026-05", reminderLevel: .normal, now: a3)
            try mac.syncBidirectionally(with: iphone, now: a3)

            let merged = try mac.offers.mergeOffers(sourceOfferId: "m19-b4", into: "m19-a4", resolution: nil, now: aMerge)
            #expect(merged.trackedAt != nil)
            try mac.syncBidirectionally(with: iphone, now: aMerge)

            for replica in [mac, iphone] {
                let pApr = try #require(try replica.wallet.fetchParticipation(offerId: "m19-a4", periodKey: "2026-04"))
                let pMay = try #require(try replica.wallet.fetchParticipation(offerId: "m19-a4", periodKey: "2026-05"))
                #expect(pApr.trackingEnabled && pApr.reminderLevel == .mustGrab)
                #expect(pMay.trackingEnabled && pMay.reminderLevel == .normal)
            }
        }
    }
}
