import CloudKit
@testable import DealRadarCore
import Foundation
import GRDB
import Testing

/// Local in-memory CloudKit zone simulator for deterministic offline sync tests.
private final class LocalSimulatedZone {
    private var records: [String: CKRecord] = [:]
    private var deletedKeys: Set<String> = []

    func save(_ record: CKRecord, clientHasSystemFields: Bool = false) -> Result<CKRecord, CKError> {
        let key = "\(record.recordType)::\(record.recordID.recordName)"
        if let existing = records[key] {
            if !clientHasSystemFields {
                let err = CKError(_nsError: NSError(
                    domain: CKErrorDomain,
                    code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: existing.copy() as! CKRecord]
                ))
                return .failure(err)
            }
        } else if clientHasSystemFields && deletedKeys.contains(key) {
            let err = CKError(_nsError: NSError(
                domain: CKErrorDomain,
                code: CKError.Code.unknownItem.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "Record not found on server"]
            ))
            return .failure(err)
        }
        let stored = record.copy() as! CKRecord
        records[key] = stored
        deletedKeys.remove(key)
        return .success(stored.copy() as! CKRecord)
    }

    func delete(recordType: String, recordID: CKRecord.ID) -> Result<Void, CKError> {
        let key = "\(recordType)::\(recordID.recordName)"
        if records.removeValue(forKey: key) != nil {
            deletedKeys.insert(key)
            return .success(())
        }
        let err = CKError(_nsError: NSError(
            domain: CKErrorDomain,
            code: CKError.Code.unknownItem.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Record not found on server"]
        ))
        return .failure(err)
    }

    func recordsOrdered(byIDs ids: [String]) -> [CKRecord] {
        var result: [CKRecord] = []
        for id in ids {
            if let match = records.values.first(where: { $0.recordID.recordName == id }) {
                result.append(match.copy() as! CKRecord)
            }
        }
        return result
    }

    func allRecords() -> [CKRecord] {
        records.values.map { $0.copy() as! CKRecord }
    }

    func count(recordType: String) -> Int {
        records.values.filter { $0.recordType == recordType }.count
    }
}

@Suite("Offline Sync Convergence Regressions (#10, #11, #25, #26)")
struct SyncConvergenceRegressionTests {
    private let t0 = "2026-12-01T08:00:00.000Z"
    private let t1 = "2026-12-10T09:00:00.000Z"
    private let t2 = "2026-12-10T10:00:00.000Z"
    private let t3 = "2026-12-10T10:05:00.000Z"
    private let tSync = "2026-12-10T11:00:00.000Z"

    private func twoWaySync(macSync: SyncApplier, phoneSync: SyncApplier, now: String) throws {
        let macDirty = try macSync.fetchDirtyRecords()
        let phoneDirty = try phoneSync.fetchDirtyRecords()

        let macToPhone = CloudKitInboundBatch(
            userProfiles: macDirty.userProfiles.compactMap { CloudKitRecordCodec.decodeUserProfile(from: CloudKitRecordCodec.encode($0)) },
            holdings: macDirty.holdings.compactMap { CloudKitRecordCodec.decodeHolding(from: CloudKitRecordCodec.encode($0)) },
            offers: macDirty.offers.compactMap { CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode($0)) },
            participations: macDirty.participations.compactMap { CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode($0)) },
            entitlements: macDirty.entitlements.compactMap { CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode($0)) },
            deletedRecordIDs: macDirty.pendingDeletes
        )
        let phoneToMac = CloudKitInboundBatch(
            userProfiles: phoneDirty.userProfiles.compactMap { CloudKitRecordCodec.decodeUserProfile(from: CloudKitRecordCodec.encode($0)) },
            holdings: phoneDirty.holdings.compactMap { CloudKitRecordCodec.decodeHolding(from: CloudKitRecordCodec.encode($0)) },
            offers: phoneDirty.offers.compactMap { CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode($0)) },
            participations: phoneDirty.participations.compactMap { CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode($0)) },
            entitlements: phoneDirty.entitlements.compactMap { CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode($0)) },
            deletedRecordIDs: phoneDirty.pendingDeletes
        )

        _ = try phoneSync.applyCloudKitBatch(macToPhone, now: now)
        _ = try macSync.applyCloudKitBatch(phoneToMac, now: now)
    }

    // MARK: - #10: Offline Track Does Not Erase Official Enrollment; Manual Lock & Rejoin Preserved

    @Test("#10: Offline iPhone Track does not erase Mac confirmed official enrollment")
    func offlineTrackPreservesOfficialEnrollment() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)
        let macWallet = WalletRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let phoneSync = SyncApplier(container: phoneDB)

        let offer = try macOffers.insertOffer(OfferRecord(
            id: "offer-reg-10",
            issuer: "招商银行",
            title: "12月消费达标礼",
            benefit: "满3000元赠50元立减金",
            category: .taskCampaign,
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))
        let wireOffer = try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(offer)))
        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(offers: [wireOffer]), now: t0)
        _ = try macSync.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "offers", id: offer.id, sentLocalRevision: offer.localRevision)
        ])

        // Mac receives official enrollment receipt at t2; offline iPhone taps Track later at t3.
        _ = try seedEnrollment(macDB, offer, sourceId: "sms-official-enroll-12", now: t2)
        _ = try phoneWallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", reminderLevel: .off, now: t3
        )

        try twoWaySync(macSync: macSync, phoneSync: phoneSync, now: tSync)

        let macAfter = try #require(try macWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        let phoneAfter = try #require(try phoneWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(macAfter.enrollmentState == .enrolled)
        #expect(phoneAfter.enrollmentState == .enrolled)
        #expect(macAfter.trackingEnabled && phoneAfter.trackingEnabled)
        #expect(macAfter.sourceIds == ["sms-official-enroll-12"])
        #expect(phoneAfter.sourceIds == ["sms-official-enroll-12"])
        #expect(macAfter.userFieldTimestamps["explicit_join"] == t3)
        #expect(phoneAfter.userFieldTimestamps["explicit_join"] == t3)
    }

    @Test("#10: Explicit manual enrollment lock still wins over peer official enrollment")
    func manualEnrollmentLockBeatsOfficialReceiptAcrossSync() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)
        let macWallet = WalletRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let phoneSync = SyncApplier(container: phoneDB)

        let offer = try macOffers.insertOffer(OfferRecord(
            id: "offer-lock-10",
            issuer: "招商银行",
            title: "人工锁测试",
            benefit: "返30",
            category: .taskCampaign,
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))
        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(offers: [
            try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(offer)))
        ]), now: t0)
        _ = try macSync.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "offers", id: offer.id, sentLocalRevision: offer.localRevision)
        ])

        // Phone explicitly marks notEnrolled (user lock) at t1; Mac records official enrollment at t2 > t1.
        _ = try phoneWallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-12", state: .notEnrolled, now: t1)
        _ = try seedEnrollment(macDB, offer, sourceId: "sms-late", now: t2)

        try twoWaySync(macSync: macSync, phoneSync: phoneSync, now: tSync)

        let macAfter = try #require(try macWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        let phoneAfter = try #require(try phoneWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(macAfter.enrollmentState == .notEnrolled)
        #expect(phoneAfter.enrollmentState == .notEnrolled)
        #expect(macAfter.userFieldTimestamps["enrollment_state"] == t1)
        #expect(phoneAfter.userFieldTimestamps["enrollment_state"] == t1)
        #expect(macAfter.sourceIds == ["sms-late"] && phoneAfter.sourceIds == ["sms-late"])
    }

    @Test("#10: Rejoin intent and official enrollment both survive either parent-child delivery order", arguments: [true, false])
    func rejoinIntentAndOfficialEnrollmentSurviveOutOfOrderDelivery(childFirst: Bool) throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)
        let macWallet = WalletRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let phoneOffers = OfferRepository(container: phoneDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let phoneSync = SyncApplier(container: phoneDB)

        let offer = try macOffers.insertOffer(OfferRecord(
            id: "offer-rejoin-10",
            issuer: "建设银行",
            title: "重新加入测试",
            benefit: "返50",
            category: .taskCampaign,
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))
        _ = try macWallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        try macWallet.stopTracking(offerId: offer.id, now: t1)

        let stoppedOffer = try #require(try macOffers.fetchOffer(id: offer.id))
        let stoppedPart = try #require(try macWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(offers: [stoppedOffer], participations: [stoppedPart]), now: t1)

        // Mac gets late official enrollment on the stopped campaign at t2; offline Phone explicitly rejoins at t3.
        _ = try seedEnrollment(macDB, offer, sourceId: "sms-rejoin", now: t2)
        _ = try phoneWallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t3)

        let phoneParent = CloudKitInboundBatch(offers: [try #require(try phoneOffers.fetchOffer(id: offer.id))])
        let phoneChild = CloudKitInboundBatch(participations: [try #require(try phoneWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))])
        for batch in childFirst ? [phoneChild, phoneParent] : [phoneParent, phoneChild] {
            _ = try macSync.applyCloudKitBatch(batch, now: tSync)
        }
        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(
            offers: [try #require(try macOffers.fetchOffer(id: offer.id))],
            participations: [try #require(try macWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))]
        ), now: tSync)

        for wallet in [macWallet, phoneWallet] {
            let row = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
            #expect(row.enrollmentState == .enrolled)
            #expect(row.trackingEnabled)
            #expect(row.reminderLevel == .normal)
            #expect(row.sourceIds == ["sms-rejoin"])
        }
    }

    // MARK: - #11: Calibration Must Not Clobber Unrelated System Fields

    @Test("#11: Offline balance calibration preserves Mac offer-merge relinks, expiresAt and credentialCode")
    func offlineCalibrationPreservesSystemOwnedFields() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)
        let macWallet = WalletRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let phoneOffers = OfferRepository(container: phoneDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let phoneSync = SyncApplier(container: phoneDB)

        let offerA = try macOffers.insertOffer(OfferRecord(
            id: "offer-A-11", issuer: "建设银行", title: "龙卡贵宾厅官方版", benefit: "6点机场贵宾厅",
            category: .taskCampaign,
            evidence: [OfferEvidence(sourceId: "src-A", kind: .official, note: "官方条款", observedAt: t0)],
            sourceIds: ["src-A"], publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        ))
        let offerB = try macOffers.insertOffer(OfferRecord(
            id: "offer-B-11", issuer: "建设银行", title: "群友分享龙卡贵宾厅", benefit: "6点贵宾厅",
            category: .taskCampaign,
            evidence: [OfferEvidence(sourceId: "src-B", kind: .community, note: "群友转发", observedAt: t0)],
            sourceIds: ["src-B"], publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        ))
        let partB = try seedEnrollment(macDB, offerB, sourceId: "src-B", now: t0)
        let entOrigin = "grant:ccb:lounge:reg11"
        let savedEnt = try #require(try macWallet.grantEntitlements([EntitlementRecord(
            originKey: entOrigin,
            family: .allowancePool,
            issuer: "建设银行",
            title: "龙卡机场贵宾厅",
            valueDisplay: "6点",
            credentialCode: nil,
            linkedOfferId: offerB.id,
            linkedParticipationId: partB.id,
            periodKey: "2026-12",
            expiresAt: nil,
            logs: [EntitlementLogEntry(originKey: "grant-0", kind: .grant, deltaMinorUnits: 600, unit: .points, effectiveAt: t0, origin: .official, createdAt: t0)],
            sourceIds: ["src-B"],
            createdAt: t0,
            systemUpdatedAt: t0
        )], now: t0).first)

        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(
            offers: [offerA, offerB].compactMap { CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode($0)) },
            participations: [try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(partB)))],
            entitlements: [try #require(CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode(savedEnt)))]
        ), now: t0)
        _ = try macSync.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "offers", id: offerA.id, sentLocalRevision: offerA.localRevision),
            SyncedRecordAck(tableName: "offers", id: offerB.id, sentLocalRevision: offerB.localRevision),
            SyncedRecordAck(tableName: "participations", id: partB.id, sentLocalRevision: partB.localRevision),
            SyncedRecordAck(tableName: "entitlements", id: savedEnt.id, sentLocalRevision: savedEnt.localRevision)
        ])

        // Mac merges Offer B into Offer A and enriches expiresAt + credentialCode at t2.
        _ = try macOffers.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: t2)
        _ = try macWallet.grantEntitlements([EntitlementRecord(
            originKey: entOrigin,
            family: .allowancePool,
            issuer: "建设银行",
            title: "龙卡机场贵宾厅",
            valueDisplay: "6点",
            credentialCode: "LOUNGE-8899",
            expiresAt: "2026-12-31",
            sourceIds: ["src-A"],
            createdAt: t0,
            systemUpdatedAt: t2
        )], now: t2)
        let expectedPartA = DeterministicUUID.participationID(offerId: offerA.id, periodKey: "2026-12", subjectHoldingId: nil)

        // Offline iPhone calibrates balance at t3 > t2; systemUpdatedAt must NOT advance.
        let phoneBase = try #require(try phoneWallet.fetchEntitlement(id: savedEnt.id))
        let calibrated = try phoneWallet.recordBalanceCheckpoint(
            entitlementId: savedEnt.id,
            checkpoint: EntitlementLogEntry(
                kind: .calibration, deltaMinorUnits: 550, unit: .points,
                effectiveAt: t3, origin: .manualIphone, createdAt: t3
            ),
            basedOn: phoneBase,
            now: t3
        )
        #expect(calibrated.systemUpdatedAt == t0)

        try twoWaySync(macSync: macSync, phoneSync: phoneSync, now: tSync)

        let macAfter = try #require(try macWallet.fetchEntitlement(id: savedEnt.id))
        let phoneAfter = try #require(try phoneWallet.fetchEntitlement(id: savedEnt.id))
        for ent in [macAfter, phoneAfter] {
            #expect(ent.linkedOfferId == offerA.id)
            #expect(ent.linkedParticipationId == expectedPartA)
            #expect(ent.expiresAt == "2026-12-31")
            #expect(ent.credentialCode == "LOUNGE-8899")
            #expect(BalanceCalculator.remainingBalance(from: ent.logs)?.minorUnits == 550)
        }
        #expect(try macOffers.fetchOffer(id: offerB.id) == nil)
        #expect(try phoneOffers.fetchOffer(id: offerB.id) == nil)
    }

    @Test("#11: Airline balance calibration keeps system fields intact and cross-device calibration undo reconciles validity")
    func airlineCalibrationPreservesSystemFieldsAndSyncsUndo() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macWallet = WalletRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let phoneSync = SyncApplier(container: phoneDB)

        let origin = "airline:csair:reg11"
        let batch = EntitlementBucket(
            label: "2027-03到期",
            quantity: ScaledQuantity(minorUnits: 500_000, unit: .miles),
            expiresAt: CivilDate(year: 2027, month: 3, day: 31)
        )
        let initial = try #require(try macWallet.grantEntitlements([EntitlementRecord(
            originKey: origin,
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠里程",
            valueDisplay: "50000里程",
            airlineMetadata: AirlineMetadata(programName: "明珠俱乐部", lastRefreshedAt: t0),
            createdAt: t0,
            systemUpdatedAt: t0
        )], now: t0).first)
        let refreshed = try macWallet.recordAirlineRefresh(
            basedOn: initial,
            verifiedMetadata: AirlineMetadata(programName: "明珠俱乐部", eliteTier: "金卡", lastRefreshedAt: t1),
            redeemableBatches: [batch],
            availableMiles: ScaledQuantity(minorUnits: 5_000_000, unit: .miles),
            now: t1
        )
        _ = try phoneSync.applyCloudKitBatch(CloudKitInboundBatch(entitlements: [
            try #require(CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode(refreshed)))
        ]), now: t1)
        _ = try macSync.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "entitlements", id: refreshed.id, sentLocalRevision: refreshed.localRevision)
        ])

        // Mac updates credentialCode/expiresAt at t2 while offline Phone calibrates at t3.
        _ = try macWallet.grantEntitlements([EntitlementRecord(
            originKey: origin,
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠里程",
            valueDisplay: "50000里程",
            credentialCode: "CZ-8888",
            expiresAt: "2027-03-31",
            createdAt: t0,
            systemUpdatedAt: t2
        )], now: t2)

        let phoneBase = try #require(try phoneWallet.fetchEntitlement(id: refreshed.id))
        let calEntry = EntitlementLogEntry(
            id: "cal-reg-11", kind: .calibration, deltaMinorUnits: 4_800_000, unit: .miles,
            effectiveAt: t3, origin: .manualIphone, createdAt: t3
        )
        let calibrated = try phoneWallet.recordBalanceCheckpoint(
            entitlementId: refreshed.id, checkpoint: calEntry, basedOn: phoneBase, now: t3
        )
        #expect(calibrated.systemUpdatedAt == refreshed.systemUpdatedAt)

        try twoWaySync(macSync: macSync, phoneSync: phoneSync, now: tSync)
        for wallet in [macWallet, phoneWallet] {
            let row = try #require(try wallet.fetchEntitlement(id: refreshed.id))
            #expect(row.credentialCode == "CZ-8888")
            #expect(row.expiresAt == "2027-03-31")
            #expect(row.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(BalanceCalculator.remainingBalance(from: row.logs)?.minorUnits == 4_800_000)
        }

        // Undo the calibration on Phone and sync back to Mac -> validity warning clears on both.
        _ = try phoneWallet.softDeleteEntitlementLog(entitlementId: refreshed.id, logId: calEntry.id, now: "2026-12-10T12:00:00.000Z")
        try twoWaySync(macSync: macSync, phoneSync: phoneSync, now: "2026-12-10T12:05:00.000Z")
        for wallet in [macWallet, phoneWallet] {
            let row = try #require(try wallet.fetchEntitlement(id: refreshed.id))
            #expect(!row.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(BalanceCalculator.remainingBalance(from: row.logs)?.minorUnits == 5_000_000)
        }
    }

    // MARK: - #25: Deterministic Convergence for Distinct-ID Same-Origin / Same-Scope Duplicates

    @Test("#25: Distinct-ID same-origin entitlements deterministically converge without mutual annihilation", arguments: [true, false])
    func distinctIDSameOriginEntitlementsConvergeDeterministically(macFirstInSnapshot: Bool) throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let phoneDB = try DatabaseContainer(inMemory: true)
        let macWallet = WalletRepository(container: macDB)
        let phoneWallet = WalletRepository(container: phoneDB)
        let macSync = SyncApplier(container: macDB)
        let phoneSync = SyncApplier(container: phoneDB)
        let macEngine = CloudKitSyncEngine(databaseContainer: macDB)
        let phoneEngine = CloudKitSyncEngine(databaseContainer: phoneDB)
        let zone = LocalSimulatedZone()

        let sharedOrigin = "sms:icbc:voucher:2026-12:slot1"
        let eMac = EntitlementRecord(
            id: "ent-mac-uuid",
            originKey: sharedOrigin,
            family: .voucherInstance,
            issuer: "工商银行",
            title: "25元立减金",
            valueDisplay: "¥25",
            credentialCode: "CODE-ICBC-25",
            logs: [EntitlementLogEntry(originKey: "grant:icbc:1", kind: .grant, deltaMinorUnits: 100, unit: .count, effectiveAt: t0, origin: .official, createdAt: t0)],
            createdAt: t0,
            systemUpdatedAt: t0
        )
        let ePhone = EntitlementRecord(
            id: "ent-phone-uuid",
            originKey: sharedOrigin,
            family: .voucherInstance,
            issuer: "工商银行",
            title: "25元立减金",
            valueDisplay: "¥25",
            credentialCode: "CODE-ICBC-25",
            logs: [EntitlementLogEntry(originKey: "grant:icbc:1", kind: .grant, deltaMinorUnits: 100, unit: .count, effectiveAt: t0, origin: .official, createdAt: t0)],
            createdAt: t0,
            systemUpdatedAt: t0
        )
        try macDB.writer.write { db in try eMac.insert(db) }
        try phoneDB.writer.write { db in try ePhone.insert(db) }

        func sendAll(engine: CloudKitSyncEngine, db: DatabaseContainer, now: String) throws -> [PendingCKDelete] {
            let pending = try engine.preparePendingChangesAndTrack()
            var saved: [CKRecord] = []
            var deleted: [CKRecord.ID] = []
            var failedSaves: [(record: CKRecord, error: CKError)] = []
            var failedDeletes: [CKRecord.ID: CKError] = [:]
            var cloudDeleted: [PendingCKDelete] = []

            for change in pending {
                switch change {
                case .saveRecord(let rid):
                    let hasSysFields = try db.writer.read { db in
                        try EntitlementRecord.fetchOne(db, key: rid.recordName)?.ckSystemFields != nil
                    }
                    guard let rec = engine.buildCKRecord(for: rid) else { continue }
                    switch zone.save(rec, clientHasSystemFields: hasSysFields) {
                    case .success(let s): saved.append(s)
                    case .failure(let e): failedSaves.append((rec, e))
                    }
                case .deleteRecord(let rid):
                    switch zone.delete(recordType: "Entitlement", recordID: rid) {
                    case .success:
                        deleted.append(rid)
                        cloudDeleted.append(PendingCKDelete(recordType: "Entitlement", recordID: rid.recordName))
                    case .failure(let e):
                        failedDeletes[rid] = e
                    }
                @unknown default:
                    break
                }
            }
            _ = try engine.applySentZoneChanges(
                savedRecords: saved,
                deletedRecordIDs: deleted,
                failedRecordSaves: failedSaves,
                failedRecordDeletes: failedDeletes,
                now: now
            )
            return cloudDeleted
        }

        // Step 1: Both peers upload their distinct-ID duplicate.
        _ = try sendAll(engine: macEngine, db: macDB, now: t0)
        _ = try sendAll(engine: phoneEngine, db: phoneDB, now: t0)
        #expect(zone.count(recordType: "Entitlement") == 2)

        // Step 2: Both peers fetch the snapshot concurrently in either order.
        let orderedIDs = macFirstInSnapshot ? ["ent-mac-uuid", "ent-phone-uuid"] : ["ent-phone-uuid", "ent-mac-uuid"]
        let snapshot = zone.recordsOrdered(byIDs: orderedIDs)
        let macFetch = try macEngine.applyFetchedZoneChanges(modifications: snapshot, deletions: [], now: t1)
        let phoneFetch = try phoneEngine.applyFetchedZoneChanges(modifications: snapshot, deletions: [], now: t1)

        // Both peers deterministically agree to keep ent-mac-uuid and delete only ent-phone-uuid.
        #expect(macFetch.orphanDeletesQueued == [PendingCKDelete(recordType: "Entitlement", recordID: "ent-phone-uuid")])
        #expect(phoneFetch.orphanDeletesQueued == [PendingCKDelete(recordType: "Entitlement", recordID: "ent-phone-uuid")])

        // Step 3-5: Both send and reconcile deletions.
        let macDeleted = try sendAll(engine: macEngine, db: macDB, now: t2)
        let phoneDeleted = try sendAll(engine: phoneEngine, db: phoneDB, now: t2)
        let macAfterDel = try macEngine.applyFetchedZoneChanges(modifications: zone.allRecords(), deletions: phoneDeleted, now: t2)
        let phoneAfterDel = try phoneEngine.applyFetchedZoneChanges(modifications: zone.allRecords(), deletions: macDeleted, now: t2)

        #expect(zone.count(recordType: "Entitlement") == 1)
        #expect(try macWallet.fetchActiveEntitlements().map(\.id) == ["ent-mac-uuid"])
        #expect(try phoneWallet.fetchActiveEntitlements().map(\.id) == ["ent-mac-uuid"])
        #expect(try macSync.fetchRemoteDeleteConflicts().isEmpty)
        #expect(try phoneSync.fetchRemoteDeleteConflicts().isEmpty)
        #expect(macAfterDel.remoteDeleteConflicts.isEmpty)
        #expect(phoneAfterDel.remoteDeleteConflicts.isEmpty)
    }

    @Test("#25: Canonical deterministic ID beats lexicographically smaller rogue ID and migrates local edits and FK links")
    func canonicalIDWinsOverRogueAndPreservesEditsAndLinks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sync = SyncApplier(container: db)

        // Local DB holds a rogue Participation ID that sorts BEFORE the canonical UUIDv5, plus a linked Entitlement.
        let canonicalPartID = DeterministicUUID.participationID(offerId: "offer-canon", periodKey: "2026-12", subjectHoldingId: nil)
        let roguePartID = "0000-rogue-part"
        let localPart = ParticipationRecord(
            id: roguePartID,
            offerId: "offer-canon",
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            quotaUseIds: ["u-local"],
            sourceIds: ["src-local"],
            syncDirty: true,
            localRevision: 1,
            createdAt: t0,
            aiUpdatedAt: t0
        )
        let linkedEnt = EntitlementRecord(
            id: "0000-rogue-ent",
            originKey: "canon:origin:1",
            family: .voucherInstance,
            issuer: "招商银行",
            title: "券",
            valueDisplay: "¥20",
            linkedOfferId: "offer-canon",
            linkedParticipationId: roguePartID,
            muted: true,
            syncDirty: true,
            localRevision: 1,
            createdAt: t0,
            systemUpdatedAt: t0,
            userFieldTs: ["muted": t1]
        )
        try db.writer.write { db in
            try localPart.insert(db)
            try linkedEnt.insert(db)
        }

        // Inbound canonical Participation and canonical Entitlement arrive from CloudKit.
        let remotePart = ParticipationRecord(
            id: canonicalPartID,
            offerId: "offer-canon",
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            quotaUseIds: ["u-remote"],
            ckSystemFields: Data("sys-part".utf8),
            syncDirty: false,
            localRevision: 0,
            createdAt: t0,
            aiUpdatedAt: t0
        )
        let canonicalEntID = DeterministicUUID.entitlementID(originKey: "canon:origin:1")
        let remoteEnt = EntitlementRecord(
            id: canonicalEntID,
            originKey: "canon:origin:1",
            family: .voucherInstance,
            issuer: "招商银行",
            title: "券",
            valueDisplay: "¥20",
            linkedOfferId: "offer-canon",
            linkedParticipationId: canonicalPartID,
            muted: false,
            ckSystemFields: Data("sys-ent".utf8),
            syncDirty: false,
            localRevision: 0,
            createdAt: t0,
            systemUpdatedAt: t0
        )

        let res = try sync.applyCloudKitBatch(CloudKitInboundBatch(
            participations: [remotePart],
            entitlements: [remoteEnt]
        ), now: t2)

        let parts = try wallet.fetchParticipations(offerId: "offer-canon")
        #expect(parts.count == 1)
        #expect(parts[0].id == canonicalPartID)
        #expect(parts[0].quotaUseIds == ["u-local", "u-remote"])
        #expect(parts[0].ckSystemFields == Data("sys-part".utf8))
        #expect(parts[0].syncDirty)

        let ents = try wallet.fetchActiveEntitlements()
        #expect(ents.count == 1)
        #expect(ents[0].id == canonicalEntID)
        #expect(ents[0].muted == true)
        #expect(ents[0].linkedParticipationId == canonicalPartID)
        #expect(ents[0].ckSystemFields == Data("sys-ent".utf8))
        #expect(ents[0].syncDirty)

        #expect(Set(res.orphanDeletesQueued) == [
            PendingCKDelete(recordType: "Participation", recordID: roguePartID),
            PendingCKDelete(recordType: "Entitlement", recordID: "0000-rogue-ent")
        ])
    }

    // MARK: - #26: Immutable Attachment serverRecordChanged Verification

    @Test("#26: Identical immutable Attachment serverRecordChanged deduplicates cleanly across sync cycles")
    func identicalImmutableAttachmentConflictDeduplicates() async throws {
        let localRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-local-\(UUID().uuidString)", isDirectory: true)
        let peerRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-peer-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: localRoot)
            try? FileManager.default.removeItem(at: peerRoot)
        }
        let localStore = try AttachmentStore(libraryRoot: localRoot)
        let peerStore = try AttachmentStore(libraryRoot: peerRoot)
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: localStore)
        let zone = LocalSimulatedZone()

        let photoBytes = Data("synthetic-immutable-poster-bytes".utf8)
        let localRef = try localStore.store(data: photoBytes, ext: "png", role: .manualPhoto)
        let peerRef = try peerStore.store(data: photoBytes, ext: "png", role: .manualPhoto)
        let offer = try offers.insertOffer(OfferRecord(
            id: "offer-reg-26",
            issuer: "中国银行",
            title: "中行手机照片测试",
            benefit: "立减20元",
            category: .directDiscount,
            attachments: [localRef],
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))

        // Peer already uploaded identical immutable bytes (at a different local file path).
        let preExisting = CloudKitRecordCodec.encodeAttachment(
            sha256: peerRef.sha256, ext: peerRef.ext, fileURL: peerStore.fileURL(for: peerRef)
        )
        _ = zone.save(preExisting)

        for _ in 1...2 {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {
                    let pending = try engine.preparePendingChangesAndTrack()
                    var saved: [CKRecord] = []
                    var failed: [(record: CKRecord, error: CKError)] = []
                    for change in pending {
                        if case .saveRecord(let rid) = change, let rec = engine.buildCKRecord(for: rid) {
                            switch zone.save(rec) {
                            case .success(let s): saved.append(s)
                            case .failure(let e): failed.append((rec, e))
                            }
                        }
                    }
                    let retries = try engine.applySentZoneChanges(
                        savedRecords: saved, deletedRecordIDs: [], failedRecordSaves: failed, now: t0
                    )
                    #expect(retries.isEmpty)
                },
                fetch: {}
            )
            if case .idle = engine.status {} else {
                Issue.record("Expected .idle status after verified attachment dedup, got \(engine.status)")
            }
        }

        let remainingPending = try await db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(remainingPending.isEmpty)
        #expect(try offers.fetchOffer(id: offer.id)?.syncDirty == false)
    }

    @Test("#26: Mismatched, forged, incomplete, or untracked Attachment conflicts never clear pending uploads")
    func mismatchedOrUntrackedAttachmentConflictsNeverClearQueue() async throws {
        enum MismatchCase: CaseIterable {
            case differentBytesWithClaimedSameSha
            case mismatchedExt
            case mismatchedShaField
            case missingAssetField
            case missingServerRecord
            case untrackedConflict
        }

        for testCase in MismatchCase.allCases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-neg-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try AttachmentStore(libraryRoot: root)
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: store)

            let localBytes = Data("original-local-photo-bytes".utf8)
            let ref = try store.store(data: localBytes, ext: "png", role: .manualPhoto)
            _ = try offers.insertOffer(OfferRecord(
                id: "offer-neg-\(testCase)",
                issuer: "中国银行",
                title: "冲突校验测试",
                benefit: "立减10元",
                category: .directDiscount,
                attachments: [ref],
                publishedAt: t0,
                createdAt: t0,
                aiUpdatedAt: t0
            ))

            let rid = CKRecord.ID(recordName: "att:\(ref.sha256)", zoneID: CloudKitRecordCodec.zoneID)
            let attRec: CKRecord
            if testCase == .untrackedConflict {
                // Build directly without tracking in engine.buildCKRecord.
                attRec = CloudKitRecordCodec.encodeAttachment(sha256: ref.sha256, ext: ref.ext, fileURL: store.fileURL(for: ref))
            } else {
                _ = try engine.preparePendingChangesAndTrack()
                attRec = try #require(engine.buildCKRecord(for: rid))
            }

            let conflictErr: CKError
            switch testCase {
            case .differentBytesWithClaimedSameSha:
                let evilURL = root.appendingPathComponent("evil.png")
                try Data("DIFFERENT-CORRUPTED-BYTES".utf8).write(to: evilURL)
                let serverRec = CloudKitRecordCodec.encodeAttachment(sha256: ref.sha256, ext: ref.ext, fileURL: evilURL)
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: serverRec]
                ))
            case .mismatchedExt:
                let serverRec = CloudKitRecordCodec.encodeAttachment(sha256: ref.sha256, ext: "jpg", fileURL: store.fileURL(for: ref))
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: serverRec]
                ))
            case .mismatchedShaField:
                let serverRec = CloudKitRecordCodec.encodeAttachment(sha256: ref.sha256, ext: ref.ext, fileURL: store.fileURL(for: ref))
                serverRec["sha256"] = String(repeating: "f", count: 64) as CKRecordValue
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: serverRec]
                ))
            case .missingAssetField:
                let serverRec = CKRecord(recordType: CloudKitRecordCodec.RecordType.attachment, recordID: rid)
                serverRec["sha256"] = ref.sha256 as CKRecordValue
                serverRec["ext"] = ref.ext as CKRecordValue
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: serverRec]
                ))
            case .missingServerRecord:
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue
                ))
            case .untrackedConflict:
                let serverRec = CloudKitRecordCodec.encodeAttachment(sha256: ref.sha256, ext: ref.ext, fileURL: store.fileURL(for: ref))
                conflictErr = CKError(_nsError: NSError(
                    domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue,
                    userInfo: [CKRecordChangedErrorServerRecordKey: serverRec]
                ))
            }

            var caughtFailure = false
            do {
                try await engine.runSyncCycle(
                    enqueue: {},
                    send: {
                        _ = try engine.applySentZoneChanges(
                            savedRecords: [], deletedRecordIDs: [],
                            failedRecordSaves: [(attRec, conflictErr)], now: t0
                        )
                    },
                    fetch: {}
                )
            } catch CloudKitSyncError.syncFailed(let failures) {
                caughtFailure = failures.contains { $0.stage == "resolve_conflict" }
            }
            #expect(caughtFailure, "Case \(testCase) must surface resolve_conflict failure")

            let pending = try await db.writer.read { db in
                try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
            }
            #expect(pending == [ref.filename], "Case \(testCase) must NOT clear pending_asset_uploads")
        }
    }

    @Test("#26: Successful upload and verified conflict share one exact-filename queue write and guard ACK identity")
    func attachmentSuccessAndConflictClearExactFilenamesInSingleQueueWrite() async throws {
        let localRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-single-local-\(UUID().uuidString)", isDirectory: true)
        let peerRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-single-peer-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: localRoot)
            try? FileManager.default.removeItem(at: peerRoot)
        }
        let localStore = try AttachmentStore(libraryRoot: localRoot)
        let peerStore = try AttachmentStore(libraryRoot: peerRoot)
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: localStore)

        let sharedBytes = Data("same-bytes-two-extensions".utf8)
        let savedPngRef = try localStore.store(data: sharedBytes, ext: "png", role: .manualPhoto)
        let savedJpgRef = try localStore.store(data: sharedBytes, ext: "jpg", role: .manualPhoto)
        let conflictBytes = Data("already-on-server-immutable-bytes".utf8)
        let conflictRef = try localStore.store(data: conflictBytes, ext: "png", role: .manualPhoto)
        let peerConflictRef = try peerStore.store(data: conflictBytes, ext: "png", role: .manualPhoto)

        _ = try offers.insertOffer(OfferRecord(
            id: "offer-single-write",
            issuer: "中国银行",
            title: "附件精确队列清理",
            benefit: "立减15元",
            category: .directDiscount,
            attachments: [savedPngRef, conflictRef],
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))
        // Seed a second queued filename sharing the same sha256 prefix with a different extension.
        try await db.writer.write { db in
            try LocalKVStore.writeCodable(
                [savedPngRef.filename, savedJpgRef.filename, conflictRef.filename],
                key: LocalKVKey.pendingAssetUploads,
                in: db,
                now: t0
            )
        }

        let savedRID = CKRecord.ID(recordName: "att:\(savedPngRef.sha256)", zoneID: CloudKitRecordCodec.zoneID)
        let conflictRID = CKRecord.ID(recordName: "att:\(conflictRef.sha256)", zoneID: CloudKitRecordCodec.zoneID)
        let savedPngRec = try #require(engine.buildCKRecord(for: savedRID))
        let conflictRec = try #require(engine.buildCKRecord(for: conflictRID))

        // Forged saved ACKs with mismatched ext or mismatched recordID must be rejected
        // without consuming the real in-flight upload or clearing pending_asset_uploads.
        let wrongExtAck = CloudKitRecordCodec.encodeAttachment(
            sha256: savedPngRef.sha256, ext: "jpg", fileURL: localStore.fileURL(for: savedJpgRef)
        )
        _ = try engine.applySentZoneChanges(savedRecords: [wrongExtAck], deletedRecordIDs: [], failedRecordSaves: [], now: t0)
        #expect(engine.recentFailures.contains { $0.stage == "ack_upload" && $0.recordID == savedRID.recordName })

        let wrongIDAck = CKRecord(recordType: CloudKitRecordCodec.RecordType.attachment, recordID: conflictRID)
        wrongIDAck["sha256"] = savedPngRef.sha256 as CKRecordValue
        wrongIDAck["ext"] = "png" as CKRecordValue
        _ = try engine.applySentZoneChanges(savedRecords: [wrongIDAck], deletedRecordIDs: [], failedRecordSaves: [], now: t0)
        #expect(engine.recentFailures.contains { $0.stage == "ack_upload" && $0.recordID == conflictRID.recordName })

        let pendingBeforeBatch = try await db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(pendingBeforeBatch == [savedPngRef.filename, savedJpgRef.filename, conflictRef.filename])

        // Install SQLite triggers to count writes to pending_asset_uploads during the mixed batch.
        try await db.writer.write { db in
            try db.execute(sql: """
                CREATE TABLE test_kv_writes (id INTEGER PRIMARY KEY AUTOINCREMENT);
                CREATE TRIGGER tr_kv_ins AFTER INSERT ON local_kv WHEN NEW.key = 'pending_asset_uploads'
                BEGIN INSERT INTO test_kv_writes(id) VALUES (NULL); END;
                CREATE TRIGGER tr_kv_upd AFTER UPDATE ON local_kv WHEN NEW.key = 'pending_asset_uploads'
                BEGIN INSERT INTO test_kv_writes(id) VALUES (NULL); END;
            """)
        }

        let peerServerRec = CloudKitRecordCodec.encodeAttachment(
            sha256: peerConflictRef.sha256, ext: peerConflictRef.ext, fileURL: peerStore.fileURL(for: peerConflictRef)
        )
        let conflictErr = CKError(_nsError: NSError(
            domain: CKErrorDomain,
            code: CKError.Code.serverRecordChanged.rawValue,
            userInfo: [CKRecordChangedErrorServerRecordKey: peerServerRec]
        ))

        try await engine.runSyncCycle(
            enqueue: {},
            send: {
                let retries = try engine.applySentZoneChanges(
                    savedRecords: [savedPngRec],
                    deletedRecordIDs: [],
                    failedRecordSaves: [(conflictRec, conflictErr)],
                    now: t1
                )
                #expect(retries.isEmpty)
            },
            fetch: {}
        )

        let writeCount = try await db.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM test_kv_writes") ?? 0
        }
        #expect(writeCount == 1)

        let remainingAfterBatch = try await db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(remainingAfterBatch == [savedJpgRef.filename])

        // Duplicate ACK after removal is rejected and does not write the queue again.
        _ = try engine.applySentZoneChanges(savedRecords: [savedPngRec], deletedRecordIDs: [], failedRecordSaves: [], now: t2)
        #expect(engine.recentFailures.contains { $0.stage == "ack_upload" && $0.recordID == savedRID.recordName })
        let writeCountAfterDup = try await db.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM test_kv_writes") ?? 0
        }
        #expect(writeCountAfterDup == 1)
    }

    @Test("#26: Missing-zone pause prevents clearing attachment queue regardless of error order", arguments: [true, false])
    func missingZonePauseDoesNotClearAttachmentQueue(zoneErrorFirst: Bool) throws {
        let localRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-pause-local-\(UUID().uuidString)", isDirectory: true)
        let peerRoot = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-pause-peer-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: localRoot)
            try? FileManager.default.removeItem(at: peerRoot)
        }
        let localStore = try AttachmentStore(libraryRoot: localRoot)
        let peerStore = try AttachmentStore(libraryRoot: peerRoot)
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: localStore)

        let savedRef = try localStore.store(data: Data("pause-saved-bytes".utf8), ext: "png", role: .manualPhoto)
        let conflictBytes = Data("pause-conflict-bytes".utf8)
        let conflictRef = try localStore.store(data: conflictBytes, ext: "png", role: .manualPhoto)
        let peerConflictRef = try peerStore.store(data: conflictBytes, ext: "png", role: .manualPhoto)

        let offer = try offers.insertOffer(OfferRecord(
            id: "offer-pause-att",
            issuer: "招商银行",
            title: "云区丢失暂停附件测试",
            benefit: "返20",
            category: .directDiscount,
            attachments: [savedRef, conflictRef],
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))

        let offerRec = try #require(engine.buildCKRecord(for: CKRecord.ID(recordName: offer.id, zoneID: CloudKitRecordCodec.zoneID)))
        let savedRec = try #require(engine.buildCKRecord(for: CKRecord.ID(recordName: "att:\(savedRef.sha256)", zoneID: CloudKitRecordCodec.zoneID)))
        let conflictRec = try #require(engine.buildCKRecord(for: CKRecord.ID(recordName: "att:\(conflictRef.sha256)", zoneID: CloudKitRecordCodec.zoneID)))

        let peerServerRec = CloudKitRecordCodec.encodeAttachment(
            sha256: peerConflictRef.sha256, ext: peerConflictRef.ext, fileURL: peerStore.fileURL(for: peerConflictRef)
        )
        let conflictErr = CKError(_nsError: NSError(
            domain: CKErrorDomain,
            code: CKError.Code.serverRecordChanged.rawValue,
            userInfo: [CKRecordChangedErrorServerRecordKey: peerServerRec]
        ))
        let zoneMissingErr = CKError(_nsError: NSError(domain: CKErrorDomain, code: CKError.Code.zoneNotFound.rawValue))

        let failedSaves: [(record: CKRecord, error: CKError)] = zoneErrorFirst
            ? [(offerRec, zoneMissingErr), (conflictRec, conflictErr)]
            : [(conflictRec, conflictErr), (offerRec, zoneMissingErr)]

        let retries = try engine.applySentZoneChanges(
            savedRecords: [savedRec],
            deletedRecordIDs: [],
            failedRecordSaves: failedSaves,
            now: t1
        )
        #expect(retries.isEmpty)

        let pause = try #require(try engine.persistedPauseState())
        #expect(pause.reason == .remoteZoneNotFound)
        #expect(engine.status == .paused(pause))

        let pending = try db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(Set(pending) == [savedRef.filename, conflictRef.filename])
    }

    @Test("#26: Transient attachment save failure keeps queue intact, rejects stale ACK, and clears on retry")
    func transientAttachmentFailureRetriesAndClearsExactFilename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reg26-retry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try AttachmentStore(libraryRoot: root)
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: store)

        let ref = try store.store(data: Data("retry-photo-bytes".utf8), ext: "png", role: .manualPhoto)
        _ = try offers.insertOffer(OfferRecord(
            id: "offer-retry-att",
            issuer: "工商银行",
            title: "附件重试测试",
            benefit: "返10",
            category: .directDiscount,
            attachments: [ref],
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        ))

        let rid = CKRecord.ID(recordName: "att:\(ref.sha256)", zoneID: CloudKitRecordCodec.zoneID)
        let firstAttempt = try #require(engine.buildCKRecord(for: rid))
        let networkErr = CKError(_nsError: NSError(domain: CKErrorDomain, code: CKError.Code.networkFailure.rawValue))

        _ = try engine.applySentZoneChanges(
            savedRecords: [],
            deletedRecordIDs: [],
            failedRecordSaves: [(firstAttempt, networkErr)],
            now: t1
        )
        #expect(engine.recentFailures.contains { $0.stage == "save_record" && $0.recordID == rid.recordName })

        // Delayed ACK for the failed attempt must be rejected because in-flight tracking was popped on failure.
        _ = try engine.applySentZoneChanges(savedRecords: [firstAttempt], deletedRecordIDs: [], failedRecordSaves: [], now: t2)
        #expect(engine.recentFailures.contains { $0.stage == "ack_upload" && $0.recordID == rid.recordName })
        let pendingBeforeRetry = try db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(pendingBeforeRetry == [ref.filename])

        // Re-build and succeed on retry -> clears exact filename.
        let retryAttempt = try #require(engine.buildCKRecord(for: rid))
        _ = try engine.applySentZoneChanges(savedRecords: [retryAttempt], deletedRecordIDs: [], failedRecordSaves: [], now: t3)
        let pendingAfterRetry = try db.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        #expect(pendingAfterRetry.isEmpty)
    }
}

private func seedEnrollment(_ db: DatabaseContainer, _ offer: OfferRecord, sourceId: String, now: String) throws -> ParticipationRecord {
    let sources = SourceRepository(container: db)
    let msg = try sources.captureSource(.init(id: sourceId, kind: .messages, streamKey: "test", receivedAt: now,
        discoverStatus: .done, rawText: offer.title + " enrollment confirmed"))
    let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: offer.issuer,
                            campaignName: offer.title, summary: msg.rawText, period: "2026-12")
    _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: msg, now: now)
    guard let row = try WalletRepository(container: db).fetchParticipation(offerId: offer.id, periodKey: "2026-12") else {
        throw WriteConflict.inactive
    }
    return row
}
