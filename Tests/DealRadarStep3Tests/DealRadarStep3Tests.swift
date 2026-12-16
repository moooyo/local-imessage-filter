import CloudKit
import DealRadarCore
import DealRadarMacEngine
import Foundation
import GRDB
import Testing

// MARK: - In-Memory Mock Notification Center Client

private final class MockNotificationCenter: NotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled: [String: PendingNotificationSnapshot] = [:]
    private(set) var scheduledCount = 0
    private(set) var removedIDs: [String] = []

    func seed(_ items: [PendingNotificationSnapshot]) {
        lock.withLock {
            for item in items { scheduled[item.identifier] = item }
        }
    }

    var allPendingIDs: Set<String> {
        lock.withLock { Set(scheduled.keys) }
    }

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        lock.withLock { Array(scheduled.values) }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        lock.withLock {
            removedIDs.append(contentsOf: identifiers)
            for id in identifiers { scheduled.removeValue(forKey: id) }
        }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        lock.withLock {
            scheduledCount += 1
            scheduled[reminder.stableID] = PendingNotificationSnapshot(
                identifier: reminder.stableID,
                title: reminder.title,
                body: reminder.body,
                fireDate: reminder.fireDate
            )
        }
    }
}

@Suite("Step 3 — CloudKit Sync, 3-Trigger Notifications & 7-Day Snapshots")
struct DealRadarStep3Tests {

    // MARK: - 1. CloudKitRecordCodec Full 6-Type Fidelity

    @Test("CloudKitRecordCodec round-trips all 5 synced entity types and immutable Attachment CKAsset")
    func testCloudKitRecordCodecRoundTrip() throws {
        let offer = OfferRecord(
            id: "o-codec",
            issuer: "招商银行",
            entityKeys: ["cmb", "sinopec"],
            title: "周五加油满200返20",
            benefit: "立返20元",
            category: .directDiscount,
            audience: .existingCustomer,
            cadence: "每周五",
            deadline: "2026-12-31",
            path: "掌上生活报名",
            fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum)]),
            fitOverride: .eligible,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-25"),
            entries: [OfferEntry(label: "报名", kind: .url, value: "https://cmb.invalid/go", purpose: .enrollment, fromPoster: true, previewImageHash: "img123")],
            attachments: [AttachmentRef(sha256: "deadbeef", ext: "png", role: .poster, sourceId: "s1")],
            evidence: [OfferEvidence(sourceId: "s1", blockId: "B1", kind: .official, note: "官方条款", assetHash: "deadbeef", regionBBox: [0.1, 0.2, 0.3, 0.4], observedAt: "2026-12-01T00:00:00Z")],
            userNotes: "个人备注",
            aiSummaryMarkdown: "- 要点1",
            followOverride: .following,
            isFavorite: true,
            userFieldTs: ["user_notes": "2026-12-02T00:00:00Z"]
        )
        let decodedOffer = try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(offer)))
        #expect(decodedOffer.id == offer.id)
        #expect(decodedOffer.fitPredicate == offer.fitPredicate)
        #expect(decodedOffer.fitOverride == .eligible)
        #expect(decodedOffer.planningRules == offer.planningRules)
        #expect(decodedOffer.attachments == offer.attachments)
        #expect(decodedOffer.entries.first?.previewImageHash == "img123")
        #expect(decodedOffer.userNotes == "个人备注")
        #expect(decodedOffer.userFieldTimestamps["user_notes"] == "2026-12-02T00:00:00Z")
        #expect(decodedOffer.ckSystemFields != nil)

        let holding = HoldingRecord(id: "h-1", kind: .card, institution: "招行", name: "经典白", network: .unionpay, tier: .platinum, cardType: .credit, last4: "0000", region: "北京")
        let decodedHolding = try #require(CloudKitRecordCodec.decodeHolding(from: CloudKitRecordCodec.encode(holding)))
        #expect(decodedHolding.canonicalInstitution == "招商银行")
        #expect(decodedHolding.tier == .platinum)

        let part = ParticipationRecord(
            offerId: offer.id, periodKey: "2026-12", enrollmentState: .enrolled, trackingEnabled: true, reminderLevel: .mustGrab,
            quotaUseIds: ["q1"], logs: [ProgressSnapshot(id: "p1", label: "¥2,400", value: ScaledQuantity(minorUnits: 240_000, unit: .cny), isManualOverride: true, origin: .manualIphone)]
        )
        let decodedPart = try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(part)))
        #expect(decodedPart.id == part.id)
        #expect(decodedPart.reminderLevel == .mustGrab)
        #expect(decodedPart.logs.count == 1)

        let ent = EntitlementRecord(
            originKey: "s1:B1:grant:CODE1", family: .pointsMilesAccount, issuer: "南航", title: "明珠里程", valueDisplay: "52000里程",
            attachments: [AttachmentRef(sha256: "cafebabe", ext: "jpg", role: .manualPhoto)],
            buckets: [EntitlementBucket(label: "2027-03到期", quantity: ScaledQuantity(minorUnits: 450_000, unit: .miles), expiresAt: CivilDate(year: 2027, month: 3, day: 31))],
            airlineMetadata: AirlineMetadata(programName: "明珠俱乐部", eliteTier: "金卡", qualifyingSegments: ScaledQuantity(minorUnits: 1250, unit: .count)),
            logs: [EntitlementLogEntry(id: "l1", kind: .balanceCheckpoint, deltaMinorUnits: 5_200_000, unit: .miles, origin: .airlineAPI)]
        )
        let decodedEnt = try #require(CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode(ent)))
        #expect(decodedEnt.id == ent.id)
        #expect(decodedEnt.canonicalIssuer == "中国南方航空")
        #expect(decodedEnt.buckets.count == 1)
        #expect(decodedEnt.airlineMetadata.qualifyingSegments?.minorUnits == 1250)
        #expect(decodedEnt.attachments.map(\.sha256) == ["cafebabe"])

        let profile = UserProfileRecord(catalogInitialized: true, interestRules: [InterestRule(mode: .exclude, dimension: .issuer, value: "bob")], primaryReminderDevice: .iphone, quietStartHour: 22, quietEndHour: 7)
        let decodedProfile = try #require(CloudKitRecordCodec.decodeUserProfile(from: CloudKitRecordCodec.encode(profile)))
        #expect(decodedProfile.quietStartHour == 22 && decodedProfile.quietEndHour == 7)
        #expect(decodedProfile.primaryReminderDevice == .iphone)

        // Attachment CKAsset round-trip
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("ck-asset-\(UUID().uuidString).png")
        try Data("png-data".utf8).write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let attRecord = CloudKitRecordCodec.encodeAttachment(sha256: "deadbeef", ext: "png", fileURL: tmpFile)
        let decodedAtt = try #require(CloudKitRecordCodec.decodeAttachmentAsset(from: attRecord))
        #expect(decodedAtt.sha256 == "deadbeef" && decodedAtt.ext == "png")
    }

    // MARK: - 2. Two-Replica serverRecordChanged Convergence & Native Zone Reset

    @Test("CloudKitSyncEngine resolves serverRecordChanged losslessly across Mac AI & offline iPhone edits and handles zone reset")
    func testServerRecordChangedAndZoneReset() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let iosDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)
        let iosOffers = OfferRepository(container: iosDB)
        let macWallet = WalletRepository(container: macDB)
        let iosWallet = WalletRepository(container: iosDB)
        let macEngine = CloudKitSyncEngine(databaseContainer: macDB)
        let iosEngine = CloudKitSyncEngine(databaseContainer: iosDB)

        let base = OfferRecord(
            id: "o-conflict",
            issuer: "招商银行",
            title: "原始标题",
            benefit: "满5000返50",
            category: .taskCampaign,
            deadline: "2026-12-20",
            aiUpdatedAt: "2026-12-01T00:00:00Z"
        )
        _ = try macOffers.insertOffer(base)
        _ = try iosOffers.insertOffer(base)

        // Offline iPhone edits user_notes, deadline & attaches a manual photo
        _ = try iosOffers.updateOfferFields(offerId: "o-conflict", patch: OfferFieldPatch(deadline: .some("2026-12-31")), basedOn: base, now: "2026-12-10T10:00:00Z")
        _ = try iosOffers.updateUserNotes(offerId: "o-conflict", notes: "iPhone离线备注", basedOn: base, now: "2026-12-10T10:00:00Z")
        _ = try iosOffers.attachMedia(offerId: "o-conflict", attachment: AttachmentRef(sha256: "phonephoto1", ext: "jpg", role: .manualPhoto), queueRemoteUpload: true)

        // Mac edits title, favorites, runs AI Fit enrichment & attaches poster
        _ = try macOffers.updateOfferFields(offerId: "o-conflict", patch: OfferFieldPatch(title: "Mac修订标题"), basedOn: base, now: "2026-12-10T10:05:00Z")
        _ = try macOffers.setFavorite(offerId: "o-conflict", isFavorite: true, now: "2026-12-10T10:05:00Z")
        let fit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        _ = try macOffers.applyAIEnrichment(
            offerId: "o-conflict",
            fitPredicate: fit,
            newAttachments: [AttachmentRef(sha256: "macposter1", ext: "png", role: .poster)],
            now: "2026-12-10T10:06:00Z"
        )

        // Simulate iPhone pushed first -> serverRecord is iPhone's CKRecord; Mac hits serverRecordChanged!
        let serverRec = CloudKitRecordCodec.encode(try #require(try iosOffers.fetchOffer(id: "o-conflict")))
        let reencoded = try #require(try macEngine.resolveServerRecordChanged(serverRecord: serverRec))
        let converged = try #require(CloudKitRecordCodec.decodeOffer(from: reencoded))

        #expect(converged.title == "Mac修订标题")
        #expect(converged.deadline == "2026-12-31")
        #expect(converged.userNotes == "iPhone离线备注")
        #expect(converged.isFavorite == true)
        #expect(converged.fitPredicate == fit)
        #expect(Set(converged.attachments.map(\.sha256)) == ["phonephoto1", "macposter1"])

        // Concurrent UserProfile edits (iPhone changes quiet hours; Mac changes primary device)
        _ = try iosWallet.updateUserProfile(quietStartHour: 22, quietEndHour: 7, now: "2026-12-10T11:00:00Z")
        _ = try macWallet.updateUserProfile(primaryReminderDevice: .both, now: "2026-12-10T11:05:00Z")
        let iosProfileCK = CloudKitRecordCodec.encode(try iosWallet.fetchUserProfile())
        _ = try macEngine.resolveServerRecordChanged(serverRecord: iosProfileCK)
        let mergedProfile = try macWallet.fetchUserProfile()
        #expect(mergedProfile.quietStartHour == 22 && mergedProfile.quietEndHour == 7)
        #expect(mergedProfile.primaryReminderDevice == .both)

        // Stop-loss: missing/deleted remote zone pauses sync persistently without wiping local synced tables.
        try iosEngine.handleRemoteZoneReset()
        #expect(try iosOffers.fetchActiveOffers().map(\.id) == ["o-conflict"])
        #expect(try iosWallet.fetchUserProfile().quietStartHour == 22)
        let persistedPause = try #require(try iosEngine.persistedPauseState())
        #expect(persistedPause.reason == .remoteZoneDeleted)
        #expect(iosEngine.status == .paused(persistedPause))
    }

    // MARK: - 3. NotificationReconciler Stable-ID Diff, Muting & Clear-All

    @Test("NotificationReconciler computes minimal stable-ID diffs, removes muted/completed items & preserves unrelated alerts")
    func testNotificationReconcilerDiff() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mockCenter = MockNotificationCenter()
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mockCenter)

        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-10T02:00:00Z")) // 10:00 CST

        // Seed an unrelated non-managed notification (must never be removed!) and a stale managed notification
        mockCenter.seed([
            PendingNotificationSnapshot(identifier: "system:unrelated", title: "Other", body: "Keep", fireDate: nil),
            PendingNotificationSnapshot(identifier: "wallet:stale-old:1d", title: "Old", body: "Gone", fireDate: now.addingTimeInterval(3600)),
        ])

        let voucher = EntitlementRecord(id: "ent-1", family: .voucherInstance, issuer: "招行", title: "25元券", valueDisplay: "¥25", expiresAt: "2026-12-20")
        _ = try walletRepo.grantEntitlements([voucher])

        // First reconcile: adds 7d + 1d for ent-1, removes stale-old, keeps system:unrelated
        let s1 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: tz)
        #expect(s1.desiredCount == 2)
        #expect(s1.addedCount == 2)
        #expect(s1.removedCount == 1)
        #expect(mockCenter.allPendingIDs.contains("system:unrelated"))
        #expect(mockCenter.allPendingIDs.contains("wallet:ent-1:7d"))
        #expect(mockCenter.allPendingIDs.contains("wallet:ent-1:1d"))

        // Second reconcile with no state change: 0 added, 0 removed, 2 unchanged!
        let s2 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: tz)
        #expect(s2.addedCount == 0 && s2.removedCount == 0 && s2.unchangedCount == 2)

        // Mute voucher (Q1) -> both wallet reminders removed cleanly!
        _ = try walletRepo.setEntitlementMuted(entitlementId: "ent-1", muted: true)
        let s3 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: tz)
        #expect(s3.desiredCount == 0 && s3.removedCount == 2)
        #expect(mockCenter.allPendingIDs == ["system:unrelated"])

        // Clear all managed reminders (E8 sync disabled) keeps unrelated notifications intact
        _ = try walletRepo.setEntitlementMuted(entitlementId: "ent-1", muted: false)
        _ = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: tz)
        await reconciler.clearAllManagedReminders()
        #expect(mockCenter.allPendingIDs == ["system:unrelated"])
    }

    // MARK: - 4. SnapshotBackupManager 7-Day Rotation & Full-Replace Restore

    @Test("SnapshotBackupManager rotates automatic snapshots to 7 and full-replace restores cleanly with safety copy & sync reset")
    func testSnapshotBackupRotationAndFullReplaceRestore() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let liveURL = tmpRoot.appendingPathComponent("library.sqlite")
        let liveContainer = try DatabaseContainer(databaseURL: liveURL)
        let offerRepo = OfferRepository(container: liveContainer)
        let backupMgr = try SnapshotBackupManager(libraryRoot: tmpRoot)

        // Insert Offer 1 and take 9 automatic snapshots -> only latest 7 automatic snapshots remain
        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-snap-1", issuer: "招行", title: "快照前活动", benefit: "返50", category: .taskCampaign, ckSystemFields: Data("old-ck".utf8), syncDirty: false)
        )
        var firstKept: BackupSnapshotInfo?
        let baseDate = try #require(ISO8601Timestamp.date(from: "2026-12-01T08:00:00Z"))
        for day in 0..<9 {
            let snap = try backupMgr.createAutomaticSnapshot(
                from: liveContainer,
                now: baseDate.addingTimeInterval(Double(day) * 86_400)
            )
            if day == 5 { firstKept = snap }
        }
        let listed = try backupMgr.listSnapshots()
        #expect(listed.count == SnapshotBackupManager.automaticRetentionCount)
        let targetSnap = try #require(firstKept)

        // Mutate live DB AFTER snapshot (insert Offer 2)
        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-after-snap", issuer: "工行", title: "快照后新增", benefit: "减10", category: .directDiscount)
        )
        #expect(try offerRepo.fetchActiveOffers().count == 2)

        // Full-replace restore into a brand-new empty root AND into liveURL with automatic pre-restore safety snapshot
        let safety = try backupMgr.restoreFullReplace(from: targetSnap.url, to: liveURL, liveContainer: liveContainer)
        #expect(safety != nil && safety?.isSafetySnapshot == true)

        // Re-open restored DB: only Offer 1 exists, ck_system_fields cleared, sync_dirty = 1 for RewardsFilterZone reset!
        let reopened = try DatabaseContainer(databaseURL: liveURL)
        let reopenedOffers = try OfferRepository(container: reopened).fetchActiveOffers()
        #expect(reopenedOffers.map(\.id) == ["o-snap-1"])
        #expect(reopenedOffers[0].ckSystemFields == nil)
        #expect(reopenedOffers[0].syncDirty == true)

        // Restore into an empty directory works cleanly too
        let emptyRootDB = tmpRoot.appendingPathComponent("empty-root/library.sqlite")
        let emptySafety = try backupMgr.restoreFullReplace(from: targetSnap.url, to: emptyRootDB)
        #expect(emptySafety == nil)
        let freshDB = try DatabaseContainer(databaseURL: emptyRootDB)
        #expect(try OfferRepository(container: freshDB).fetchActiveOffers().map(\.id) == ["o-snap-1"])

        // Invalid SQLite file is deterministically rejected before touching live DB
        let bogusURL = tmpRoot.appendingPathComponent("bogus.sqlite")
        let bogusQ = try DatabaseQueue(path: bogusURL.path)
        try bogusQ.write { db in try db.execute(sql: "CREATE TABLE dummy (id INT)") }
        #expect(throws: SnapshotBackupError.self) {
            try backupMgr.restoreFullReplace(from: bogusURL, to: emptyRootDB)
        }
    }
}
