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
}
