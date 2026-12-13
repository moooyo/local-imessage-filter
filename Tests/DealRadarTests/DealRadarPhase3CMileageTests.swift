@testable import DealRadarAI
@testable import DealRadarCore
import DealRadarSync
import Foundation
import Testing

@Suite("DealRadar Phase 3C Airline Mileage Tracker Tests")
struct DealRadarPhase3CMileageTests {

    private func makeTempRepository(label: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-phase3c-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    @Test("Featured domestic 4 presets cover Air China, China Eastern, China Southern, and Juneyao with accurate expiry policies")
    func testFeaturedDomesticFourPresets() {
        let featured = AirlineMileageCatalog.featuredDomesticFour
        #expect(featured.map(\.issuerName) == ["中国国航", "中国东方航空", "中国南方航空", "吉祥航空"])
        #expect(featured[0].expiryPolicy == .fixedPerBatch && featured[0].expiryMonths == 36)
        #expect(featured[1].expiryPolicy == .rollingActivity && featured[1].expiryMonths == 36)
        #expect(featured[2].expiryPolicy == .fixedPerBatch && featured[2].expiryMonths == 36)
        #expect(featured[3].expiryPolicy == .fixedPerBatch && featured[3].expiryMonths == 36)
        for preset in featured {
            #expect(preset.portalURL != nil)
            #expect(preset.mileagePageURL != nil)
            #expect(!preset.keepAliveTip.isEmpty)
        }
    }

    @Test("AirlineMileageSMSExtractor parses flight credits, expiry alerts, WebView JSON, and ignores OTPs & future campaign ads")
    func testSMSAndWebViewJSONExtractor() throws {
        let now = Date(timeIntervalSince1970: 1_785_000_000)

        // 1. Air China flight credit + balance SMS
        let caSMS = try #require(AirlineMileageSMSExtractor.extractFromSMS(
            sender: "95583",
            text: "【中国国航】尊敬的凤凰知音金卡会员，您乘坐CA1831航班已累积1250公里里程已入账，当前可用里程32,450公里。",
            receivedAt: now
        ))
        #expect(caSMS.issuerName == "中国国航")
        #expect(caSMS.tierName == "金卡")
        #expect(abs((caSMS.availableBalance ?? 0) - 32_450) < 0.001)
        #expect(abs((caSMS.signedDelta ?? 0) - 1250) < 0.001)

        // 2. China Southern expiry warning SMS
        let czSMS = try #require(AirlineMileageSMSExtractor.extractFromSMS(
            sender: "95539",
            text: "【中国南方航空】明珠俱乐部温馨提示：您有3,800公里里程将于2026年12月31日到期，请及时兑换使用。",
            receivedAt: now
        ))
        #expect(czSMS.issuerName == "中国南方航空")
        #expect(czSMS.expiringBatches.count == 1)
        #expect(abs(czSMS.expiringBatches[0].milesAmount - 3800) < 0.001)

        // 3. Juneyao redemption deduction SMS
        let hoSMS = try #require(AirlineMileageSMSExtractor.extractFromSMS(
            sender: "95520",
            text: "【吉祥航空】您本次兑换机票已扣减500积分，当前积分余额1280积分。",
            receivedAt: now
        ))
        #expect(hoSMS.issuerName == "吉祥航空")
        #expect(abs((hoSMS.signedDelta ?? 0) - (-500)) < 0.001)
        #expect(abs((hoSMS.availableBalance ?? 0) - 1280) < 0.001)

        // 4. Reject OTP and future promotional campaign ads
        #expect(AirlineMileageSMSExtractor.extractFromSMS(
            sender: "95583",
            text: "【中国国航】您的登录验证码为 654321，5分钟内有效。"
        ) == nil)
        #expect(AirlineMileageSMSExtractor.extractFromSMS(
            sender: "95530",
            text: "【东方航空】即日起至2026年11月30日，报名并飞行满3次额外赠送3000东方万里行积分。"
        ) == nil)

        // 5. WebView intercepted JSON payload extraction (balance + batch expiry + tier + masked cardNo)
        let jsonBlob = """
        {
          "memberInfo": {
            "cardNo": "CA1234568848",
            "tierName": "白金卡",
            "availableMileage": 68500
          },
          "expireList": [
            { "expireDate": "2026-12-31", "mileage": 4200 },
            { "expireDate": "2027-06-30", "mileage": 9100 }
          ]
        }
        """
        let webSnapshot = AirlineMileageSMSExtractor.parseTextSnapshot(
            "我的里程中心",
            interceptedJSONBlobs: [jsonBlob],
            defaultIssuer: "中国国航"
        )
        #expect(abs((webSnapshot.availableBalance ?? 0) - 68_500) < 0.001)
        #expect(webSnapshot.tierName == "白金卡")
        #expect(webSnapshot.memberNumberMasked == "****8848")
        #expect(webSnapshot.expiringBatches.count == 2)
        #expect(abs(webSnapshot.expiringBatches[0].milesAmount - 4200) < 0.001)
        #expect(abs(webSnapshot.expiringBatches[1].milesAmount - 9100) < 0.001)
    }

    @Test("DealRepository persists mileage accounts, derives checkpoint+delta balance, synthesizes rolling expiry, and deduplicates SMS")
    func testRepositoryMileagePersistenceRollingAndIdempotency() async throws {
        let (repo, dir) = try makeTempRepository(label: "repo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let seeded = try await repo.seedPresetMileageAccounts(AirlineMileageCatalog.featuredDomesticFour)
        #expect(seeded.count == 4)
        // Idempotent re-seed creates 0 duplicates.
        let reseeded = try await repo.seedPresetMileageAccounts(AirlineMileageCatalog.featuredDomesticFour)
        #expect(reseeded.isEmpty)

        let ceair = try #require(await repo.loadMileageAccount(issuerName: "中国东方航空"))
        let t1 = Date(timeIntervalSince1970: 1_780_000_000)
        let t2 = t1.addingTimeInterval(3600)

        // 1. WebView checkpoint sets 20,000 points and marks session active.
        let afterCP = try await repo.appendMileageCheckpoint(
            accountID: ceair.id,
            balance: 20_000,
            asOf: t1,
            source: .webview,
            tierName: "银卡",
            note: "官网抓取"
        )
        #expect(afterCP.sessionStatus == .active)
        #expect(abs(afterCP.currentBalance - 20_000) < 0.001)

        // 2. Subsequent flight SMS adds +1,500 delta; duplicate sourceMessageID is ignored!
        let (afterDelta, inserted1) = try await repo.appendMileageDelta(
            accountID: ceair.id,
            signedDelta: 1500,
            effectiveAt: t2,
            source: .sms,
            sourceMessageID: "msg-mu-flight-1",
            note: "MU5101 航班入账"
        )
        let (_, inserted2) = try await repo.appendMileageDelta(
            accountID: ceair.id,
            signedDelta: 1500,
            effectiveAt: t2,
            source: .sms,
            sourceMessageID: "msg-mu-flight-1",
            note: "MU5101 重复扫描"
        )
        #expect(inserted1 == true)
        #expect(inserted2 == false)
        #expect(abs(afterDelta.currentBalance - 21_500) < 0.001)
        #expect(abs(afterDelta.verifiedBalance - 20_000) < 0.001)
        #expect(abs(afterDelta.estimatedDelta - 1500) < 0.001)

        // 3. China Eastern (rolling 36 months) synthesizes an automatic rolling keep-alive expiry batch!
        let rollingBatches = afterDelta.effectiveExpiryBatches(now: t2)
        #expect(rollingBatches.count == 1)
        #expect(rollingBatches[0].source == .derivedRolling)
        #expect(abs(rollingBatches[0].milesAmount - 21_500) < 0.001)

        // 4. Excluding the delta rolls balance back cleanly to 20,000.
        let deltaEventID = try #require(afterDelta.events.first(where: { $0.kind == .delta })?.id)
        let afterExclude = try await repo.setMileageEventExcluded(accountID: ceair.id, eventID: deltaEventID, isExcluded: true)
        #expect(abs(afterExclude.currentBalance - 20_000) < 0.001)

        // 5. observeMileageAccounts emits live accounts.
        var stream = repo.observeMileageAccounts().makeAsyncIterator()
        let observed = try #require(try await stream.next())
        #expect(observed.count == 4)
    }

    @Test("MileageRecordCodec E2EE round-trip, CRDT merge commutativity, local sessionStatus preservation, and WidgetSnapshot mileage summaries")
    func testMileageCloudKitSyncCodecCRDTAndWidgetSnapshot() async throws {
        let (macRepo, macDir) = try makeTempRepository(label: "mac-sync")
        let (iosRepo, iosDir) = try makeTempRepository(label: "ios-sync")
        defer {
            try? FileManager.default.removeItem(at: macDir)
            try? FileManager.default.removeItem(at: iosDir)
        }

        // 1. Both Mac and iPhone independently seed Air China -> MUST share identical deterministic UUID!
        let macSeeded = try await macRepo.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        let iosSeeded = try await iosRepo.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        #expect(macSeeded.first?.id == iosSeeded.first?.id)
        let accountID = try #require(macSeeded.first?.id)

        let now = Date(timeIntervalSince1970: 1_786_000_000)
        // Mac scrapes WebView checkpoint (sessionStatus = .active) + 1 expiring batch in 40 days.
        let macUpdated = try await macRepo.appendMileageCheckpoint(
            accountID: accountID,
            balance: 42_000,
            asOf: now,
            source: .webview,
            tierName: "金卡",
            memberNumberMasked: "****8848",
            expiringBatches: [
                ParsedMileageExpiryBatch(expireDate: now.addingTimeInterval(40 * 86_400), milesAmount: 3500, note: "年底到期")
            ],
            note: "官网抓取"
        )
        #expect(macUpdated.sessionStatus == .active)
        #expect(try await macRepo.loadDirtyMileageAccountIDs() == [accountID])

        // 2. Encode to E2EE CKRecord -> verify plaintext payload is absent and local sessionStatus is stripped!
        let ckRecord = try MileageRecordCodec.encode(account: macUpdated, existingSystemFields: nil)
        #expect(ckRecord.encryptedValues["encryptedMileageJSON"] != nil)
        #expect(ckRecord["payloadJSON"] == nil)
        let decoded = try MileageRecordCodec.decode(record: ckRecord)
        #expect(decoded.sessionStatus == .unlinked)
        #expect(abs(decoded.currentBalance - 42_000) < 0.001)
        #expect(decoded.batches.count == 1)

        // 3. iPhone adds an offline flight delta (+1,200) after checkpoint time, then applies Mac's remote record.
        _ = try await iosRepo.appendMileageDelta(
            accountID: accountID,
            signedDelta: 1200,
            effectiveAt: now.addingTimeInterval(3600),
            source: .manual,
            note: "iPhone 记一笔"
        )
        let (mergedOnIOS, needsPushBack) = try await iosRepo.applyRemoteMileageAccount(
            decoded,
            systemFields: MileageRecordCodec.encodeSystemFields(of: ckRecord)
        )
        #expect(needsPushBack == true) // iPhone had offline delta, so merged differs from Mac's remote record!
        #expect(abs(mergedOnIOS.verifiedBalance - 42_000) < 0.001)
        #expect(abs(mergedOnIOS.estimatedDelta - 1200) < 0.001)
        #expect(abs(mergedOnIOS.currentBalance - 43_200) < 0.001)
        #expect(mergedOnIOS.sessionStatus == .unlinked)
        #expect(mergedOnIOS.batches.count == 1)

        // Applying merged back to Mac preserves Mac's `.active` local sessionStatus AND converges balance to 43,200!
        let pushBackRecord = try MileageRecordCodec.encode(account: mergedOnIOS, existingSystemFields: nil)
        let pushBackDecoded = try MileageRecordCodec.decode(record: pushBackRecord)
        let (mergedOnMac, macNeedsPushBack) = try await macRepo.applyRemoteMileageAccount(pushBackDecoded)
        #expect(macNeedsPushBack == false)
        #expect(mergedOnMac.sessionStatus == .active)
        #expect(abs(mergedOnMac.currentBalance - 43_200) < 0.001)
        #expect(try await macRepo.loadDirtyMileageAccountIDs().isEmpty)

        // 4. WidgetSnapshot includes mileage totals, qualifying segments, 90-day expiring count, and top accounts, and round-trips JSON.
        var widgetAccount = mergedOnIOS
        widgetAccount.qualifyingSegments = 8.5
        let snapshot = WidgetSnapshotStore.buildSnapshot(from: [], mileageAccounts: [widgetAccount], now: now)
        #expect(abs(snapshot.totalTrackedMiles - 43_200) < 0.001)
        #expect(abs(snapshot.totalTrackedSegments - 8.5) < 0.001)
        #expect(abs(snapshot.mileageExpiringWithin90Days - 3500) < 0.001)
        #expect(snapshot.topMileageAccounts.count == 1)
        #expect(snapshot.topMileageAccounts[0].issuerName == "中国国航")
        #expect(abs(snapshot.topMileageAccounts[0].qualifyingSegments - 8.5) < 0.001)
        #expect(snapshot.topMileageAccounts[0].nextExpiryDays == 40)

        let snapURL = iosDir.appendingPathComponent("widget-snapshot.json")
        try WidgetSnapshotStore.write(snapshot, to: snapURL)
        let restored = try #require(WidgetSnapshotStore.read(from: snapURL))
        #expect(restored == snapshot)
    }

    @Test("Cross-device duplicate SMS ingestion converges without UNIQUE collision and expiry-only SMS stays idempotent")
    func crossDeviceSMSDedupAndExpiryIdempotency() async throws {
        let (repoA, dirA) = try makeTempRepository(label: "mileage-sms-a")
        let (repoB, dirB) = try makeTempRepository(label: "mileage-sms-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let now = Date(timeIntervalSince1970: 1_786_000_123.456) // intentionally sub-second
        let creditSMS = "【中国国航】您的凤凰知音账户于2026年08月15日 1,200公里已入账，感谢乘坐国航航班。"
        let creditSnap = try #require(AirlineMileageSMSExtractor.extractFromSMS(sender: "95583", text: creditSMS, receivedAt: now))
        // Finding #5: flight credit date MUST NOT produce a false expiry batch!
        #expect(creditSnap.signedDelta == 1200)
        #expect(creditSnap.expiringBatches.isEmpty)

        // Both devices independently ingest the exact same SMS (same sourceMessageID).
        let resA = try #require(await repoA.ingestAirlineMileageSMS(snapshot: creditSnap, sourceMessageID: "sms-ca-1001", receivedAt: now, snippet: creditSMS))
        let resB = try #require(await repoB.ingestAirlineMileageSMS(snapshot: creditSnap, sourceMessageID: "sms-ca-1001", receivedAt: now, snippet: creditSMS))
        #expect(resA.account.events.first?.id == resB.account.events.first?.id)

        // CloudKit encode/decode round-trip (ISO-8601 truncates sub-seconds) MUST NOT throw UNIQUE error or loop needsPushBack.
        let encoded = try MileageRecordCodec.encode(account: resA.account, existingSystemFields: nil)
        let decoded = try MileageRecordCodec.decode(record: encoded)
        let (mergedB, needsPushBack) = try await repoB.applyRemoteMileageAccount(decoded)
        #expect(mergedB.events.count == 1)
        #expect(abs(mergedB.currentBalance - 1200) < 0.001)
        // Re-applying identical remote record should never trigger spurious push-back from sub-second `lastActivityAt`.
        let encodedB = try MileageRecordCodec.encode(account: mergedB, existingSystemFields: nil)
        let decodedB = try MileageRecordCodec.decode(record: encodedB)
        let (_, pushBackAgain) = try await repoB.applyRemoteMileageAccount(decodedB)
        #expect(pushBackAgain == false)
        _ = needsPushBack

        // Finding #2: expiry-only SMS is idempotent and never resurrects a resolved batch.
        let expirySMS = "【中国国航】温馨提示：您有 2,500公里里程将于2027年12月31日到期，请及时兑换使用。"
        let expirySnap = try #require(AirlineMileageSMSExtractor.extractFromSMS(sender: "95583", text: expirySMS, receivedAt: now))
        #expect(expirySnap.availableBalance == nil && expirySnap.signedDelta == nil)
        #expect(expirySnap.expiringBatches.count == 1)

        let firstIngest = try #require(await repoA.ingestAirlineMileageSMS(snapshot: expirySnap, sourceMessageID: "sms-ca-exp-1", receivedAt: now, snippet: expirySMS))
        #expect(firstIngest.didMutate == true)
        let batchID = try #require(firstIngest.account.batches.first?.id)

        // User marks batch resolved, then re-scans the same expiry-only SMS.
        try await repoA.setMileageExpiryBatchResolved(batchID: batchID, accountID: firstIngest.account.id, isResolved: true)
        try await repoA.markMileageAccountsSynced(ids: [firstIngest.account.id])

        let secondIngest = try #require(await repoA.ingestAirlineMileageSMS(snapshot: expirySnap, sourceMessageID: "sms-ca-exp-1", receivedAt: now, snippet: expirySMS))
        #expect(secondIngest.didMutate == false)
        #expect(secondIngest.account.batches.first(where: { $0.id == batchID })?.isResolved == true)
        #expect(try await repoA.loadDirtyMileageAccountIDs().isEmpty)
    }

    @Test("Deleted expiry batch tombstone syncs cleanly and resetAllData clears all mileage tables")
    func batchTombstoneSyncAndResetAllData() async throws {
        let (repoA, dirA) = try makeTempRepository(label: "mileage-tomb-a")
        let (repoB, dirB) = try makeTempRepository(label: "mileage-tomb-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let seededA = try await repoA.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[2]]) // China Southern
        let accountID = try #require(seededA.first?.id)
        let baseDate = Date(timeIntervalSince1970: 1_786_000_000)

        let withBatch = try await repoA.appendMileageCheckpoint(
            accountID: accountID,
            balance: 30_000,
            asOf: baseDate,
            source: .manual,
            expiringBatches: [
                ParsedMileageExpiryBatch(expireDate: baseDate.addingTimeInterval(60 * 86_400), milesAmount: 4000, note: "测试批次")
            ]
        )
        let batchID = try #require(withBatch.batches.first?.id)

        // Sync initial batch to device B.
        let initialRemote = try MileageRecordCodec.decode(record: try MileageRecordCodec.encode(account: withBatch, existingSystemFields: nil))
        let (syncedB, _) = try await repoB.applyRemoteMileageAccount(initialRemote)
        #expect(syncedB.effectiveExpiryBatches(now: baseDate).count == 1)

        // Delete batch on device A (writes soft-delete tombstone with newer updatedAt) and sync to B.
        try await Task.sleep(for: .seconds(1.1))
        try await repoA.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
        let afterDeleteA = try #require(await repoA.loadMileageAccount(id: accountID))
        #expect(afterDeleteA.effectiveExpiryBatches(now: baseDate).isEmpty)
        #expect(afterDeleteA.batches.first(where: { $0.id == batchID })?.isDeleted == true)

        let deleteRemote = try MileageRecordCodec.decode(record: try MileageRecordCodec.encode(account: afterDeleteA, existingSystemFields: nil))
        let (afterSyncB, _) = try await repoB.applyRemoteMileageAccount(deleteRemote)
        #expect(afterSyncB.effectiveExpiryBatches(now: baseDate).isEmpty)

        // Finding #4: resetAllData clears all mileage accounts and sync state.
        try await repoA.resetAllData()
        #expect(try await repoA.loadMileageAccounts(includeDeleted: true).isEmpty)
        #expect(try await repoA.loadDirtyMileageAccountIDs().isEmpty)
    }

    @Test("WebView JSON key dispatch and nextExpiryBatch skipping stale past batches")
    func webViewJSONAndPastBatchSkip() throws {
        let now = Date(timeIntervalSince1970: 1_786_000_000)
        // Finding #6: top-level summary with `levelEndDate` must NOT create a bogus expiry batch,
        // while a dedicated expiry row with `expireDate` + `expireMileage` MUST be parsed.
        let jsonBlob = """
        {
          "memberSummary": {
            "availableMileage": 56000,
            "tierName": "白金卡",
            "levelEndDate": "2027-03-31"
          },
          "expiryList": [
            { "expireDate": "2026-12-31", "expireMileage": 3200 }
          ]
        }
        """
        let snap = AirlineMileageSMSExtractor.parseTextSnapshot(
            "",
            interceptedJSONBlobs: [jsonBlob],
            defaultIssuer: "中国东方航空",
            referenceDate: now
        )
        #expect(snap.availableBalance == 56_000)
        #expect(snap.tierName == "白金卡")
        #expect(snap.expiringBatches.count == 1)
        #expect(snap.expiringBatches.first?.milesAmount == 3200)

        // Finding #8: past unresolved batch must not mask a future batch in `nextExpiryBatch(now:)`.
        let accountID = UUID()
        let pastBatch = MileageExpiryBatch(
            accountID: accountID,
            expireDate: now.addingTimeInterval(-10 * 86_400),
            milesAmount: 500,
            source: .manual
        )
        let futureBatch = MileageExpiryBatch(
            accountID: accountID,
            expireDate: now.addingTimeInterval(25 * 86_400),
            milesAmount: 2800,
            source: .manual
        )
        let account = MileageAccount(
            id: accountID,
            issuerName: "中国国航",
            programName: "凤凰知音",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            verifiedBalance: 20_000,
            currentBalance: 20_000,
            batches: [pastBatch, futureBatch]
        )
        let next = try #require(account.nextExpiryBatch(now: now))
        #expect(next.id == futureBatch.id)
        #expect(next.milesAmount == 2800)
    }

    @Test("Same-second events/batches converge without push-back loop, deleted accounts resist SMS resurrection, and JSON/SMS/Widget edge cases hold")
    func round2HardeningRegressions() async throws {
        let (repoA, dirA) = try makeTempRepository(label: "mileage-r2-a")
        let (repoB, dirB) = try makeTempRepository(label: "mileage-r2-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let sameSecond = Date(timeIntervalSince1970: 1_786_100_000)
        let seededA = try await repoA.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        let accountID = try #require(seededA.first?.id)

        // 1. Two events in the exact same whole second + two batches on the same expireDate MUST NOT loop needsPushBack.
        _ = try await repoA.appendMileageDelta(accountID: accountID, signedDelta: 1000, effectiveAt: sameSecond, source: .manual, note: "ev1")
        _ = try await repoA.appendMileageDelta(accountID: accountID, signedDelta: 500, effectiveAt: sameSecond, source: .manual, note: "ev2")
        let sharedExpDate = sameSecond.addingTimeInterval(35 * 86_400)
        try await repoA.upsertMileageExpiryBatch(MileageExpiryBatch(id: UUID(), accountID: accountID, expireDate: sharedExpDate, milesAmount: 1000, source: .manual, note: "b1", updatedAt: sameSecond))
        try await repoA.upsertMileageExpiryBatch(MileageExpiryBatch(id: UUID(), accountID: accountID, expireDate: sharedExpDate, milesAmount: 2000, source: .manual, note: "b2", updatedAt: sameSecond))

        let loadedA = try #require(await repoA.loadMileageAccount(id: accountID))
        let remoteFromA = try MileageRecordCodec.decode(record: try MileageRecordCodec.encode(account: loadedA, existingSystemFields: nil))
        let (syncedB, pushB1) = try await repoB.applyRemoteMileageAccount(remoteFromA)
        #expect(pushB1 == false)
        // Re-applying identical remote record on B (now local exists!) MUST stay needsPushBack == false!
        let (_, pushB2) = try await repoB.applyRemoteMileageAccount(remoteFromA)
        #expect(pushB2 == false)
        #expect(syncedB.events.count == 2)
        #expect(syncedB.batches.count == 2)

        // Commutativity on equal-timestamp batch tie-break: merge(X, Y) == merge(Y, X).
        let tieBatchID = UUID()
        var accX = syncedB
        var accY = syncedB
        accX.batches = [MileageExpiryBatch(id: tieBatchID, accountID: accountID, expireDate: sharedExpDate, milesAmount: 1500, source: .manual, note: "alpha", updatedAt: sameSecond)]
        accY.batches = [MileageExpiryBatch(id: tieBatchID, accountID: accountID, expireDate: sharedExpDate, milesAmount: 1500, source: .sms, note: "beta", updatedAt: sameSecond)]
        #expect(MileageSyncMergeService.merge(local: accX, remote: accY).batches == MileageSyncMergeService.merge(local: accY, remote: accX).batches)

        // 2. Soft-deleted account MUST NOT be silently resurrected by SMS rescan, while explicit re-seeding restores history.
        try await repoA.softDeleteMileageAccount(id: accountID)
        let sms = "【中国国航】您的凤凰知音账户于2026年08月15日 800公里已入账，感谢乘坐国航航班。"
        let smsSnap = try #require(AirlineMileageSMSExtractor.extractFromSMS(sender: "95583", text: sms, receivedAt: sameSecond))
        let rescanOutcome = try #require(await repoA.ingestAirlineMileageSMS(snapshot: smsSnap, sourceMessageID: "sms-after-delete", receivedAt: sameSecond, snippet: sms))
        #expect(rescanOutcome.didMutate == false)
        #expect(try await repoA.loadMileageAccounts().isEmpty)

        // Explicit user re-seed restores the account with its prior 1,500 balance intact.
        let reseeded = try await repoA.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        #expect(reseeded.count == 1)
        #expect(abs((reseeded.first?.currentBalance ?? 0) - 1500) < 0.001)

        // 3. JSON parser: `invalidMileage` + `invalidDate`, expiry row `"mileage"` not polluting balance, and JSON booleans ignored.
        let trickyJSON = """
        {
          "isPointValid": true,
          "hasAvailableBalance": false,
          "expireList": [
            { "invalidDate": "2026-12-31", "invalidMileage": 3200 },
            { "expireDate": "2027-06-30", "mileage": 9100 }
          ]
        }
        """
        let jsonSnap = AirlineMileageSMSExtractor.parseTextSnapshot(
            "当前可用里程：45,000公里",
            interceptedJSONBlobs: [trickyJSON],
            defaultIssuer: "中国国航",
            referenceDate: sameSecond
        )
        #expect(jsonSnap.availableBalance == 45_000)
        #expect(jsonSnap.expiringBatches.count == 2)
        #expect(Set(jsonSnap.expiringBatches.map(\.milesAmount)) == Set([3200, 9100]))

        // 4. SMS regex: bare "使用" in expiry advice must NOT create a debit, and non-mileage numbers before "将于...到期" must NOT create expiry batches.
        let adviceSMS = "【中国南方航空】明珠俱乐部温馨提示：您有3,800公里里程将于2026年12月31日到期，您可使用3,800公里兑换机票。"
        let adviceSnap = try #require(AirlineMileageSMSExtractor.extractFromSMS(sender: "95539", text: adviceSMS, receivedAt: sameSecond))
        #expect(adviceSnap.signedDelta == nil)
        #expect(adviceSnap.expiringBatches.count == 1)
        #expect(adviceSnap.expiringBatches.first?.milesAmount == 3800)

        let tierSMS = "【东方航空】您的2026年白金卡等级将于2027年3月31日到期，可用积分56,000分。"
        let tierSnap = try #require(AirlineMileageSMSExtractor.extractFromSMS(sender: "95530", text: tierSMS, receivedAt: sameSecond))
        #expect(tierSnap.availableBalance == 56_000)
        #expect(tierSnap.expiringBatches.isEmpty)

        // 5. Repeated expiry-only imports via `upsertParsedMileageExpiryBatches` deduplicate deterministically by day.
        let expParsed = [ParsedMileageExpiryBatch(expireDate: sameSecond.addingTimeInterval(50 * 86_400), milesAmount: 4200, note: "截图")]
        let afterFirstBatch = try await repoA.upsertParsedMileageExpiryBatches(expParsed, accountID: accountID, source: .screenshot, replaceBatchesFromSameSource: true)
        let afterSecondBatch = try await repoA.upsertParsedMileageExpiryBatches(expParsed, accountID: accountID, source: .screenshot, replaceBatchesFromSameSource: true)
        #expect(afterFirstBatch.effectiveExpiryBatches(now: sameSecond).count == afterSecondBatch.effectiveExpiryBatches(now: sameSecond).count)

        // 6. WidgetSnapshot.MileageAccountSummary dynamically advances countdown across calendar days via `nextExpiryDate`.
        let widgetSnap = WidgetSnapshotStore.buildSnapshot(from: [], mileageAccounts: [afterSecondBatch], now: sameSecond)
        let summary = try #require(widgetSnap.topMileageAccounts.first)
        #expect(summary.nextExpiryDate != nil)
        let initialDays = try #require(summary.resolvedNextExpiryDays(now: sameSecond))
        let tenDaysLater = try #require(summary.resolvedNextExpiryDays(now: sameSecond.addingTimeInterval(10 * 86_400)))
        #expect(initialDays - tenDaysLater == 10)
    }

    @Test("Pure bank transaction alert guard rejects spend notifications while preserving hybrid spend+promo SMS, and AirlineMileageAPIClient replays captured tokens directly")
    func pureTransactionGuardAndDirectMileageAPIClient() async throws {
        // 1. Exact real-world CCB spend alert MUST be deterministically rejected as a pure transaction notification.
        let ccbSpendSMS = "【建设银行】您尾号9043的龙卡信用卡12月11日16:35在财付通-尹山湖景...消费2600.00元，当前可用额度70685.04元。"
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "106980095533", text: ccbSpendSMS) == true)

        // Short-circuit inside `OfferIntelligenceEngine.analyze` returns `isDeal = false` without touching any LLM.
        let analyzer = OfferIntelligenceEngine()
        let result = try await analyzer.analyze(
            input: DealAnalysisInput(sender: "106980095533", text: ccbSpendSMS, receivedAt: Date()),
            settings: AppSettings()
        )
        #expect(result.isDeal == false)
        #expect(result.providerName == "Deterministic Transaction Guard")

        // Hybrid spend + promo SMS and instant discount receipts MUST NOT be blocked.
        let hybridSMS = "【建设银行】您尾号9043的龙卡信用卡12月11日消费500元，可用额度70000元。【活动】本月累计消费满3000元返100元立减金。"
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "95533", text: hybridSMS) == false)

        let discountReceipt = "【招商银行】尾号1234消费100.00元，随机立减5.00元，当前可用额度50000元。"
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "95555", text: discountReceipt) == false)

        // 2. AirlineAuthSessionCredential cookie matching, domain whitelist, and privacy-safe schema summary.
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [
                StoredHTTPCookie(name: "SESSION", value: "secret_token_xyz", domain: ".airchina.com.cn", path: "/", isSecure: true),
                StoredHTTPCookie(name: "OTHER", value: "wrong_domain", domain: ".example.com", path: "/", isSecure: true)
            ],
            authHeaders: ["Authorization": "Bearer secret_jwt_123"],
            endpoints: [
                AirlineCapturedEndpoint(
                    urlString: "https://ffp.airchina.com.cn/api/member/mileage",
                    method: "GET",
                    extraHeaders: ["X-Channel": "WEB"]
                )
            ]
        )
        #expect(cred.hasDirectAPIEndpoints == true)
        let targetURL = try #require(URL(string: "https://ffp.airchina.com.cn/api/member/mileage"))
        #expect(cred.cookieHeader(for: targetURL) == "SESSION=secret_token_xyz")
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(targetURL, for: "中国国航") == true)
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(try #require(URL(string: "https://evil.example.com/api")), for: "中国国航") == false)

        // Schema summary must strip all personal values (card number, balance, token) and emit types only.
        let sampleJSON = #"{"cardNo":"CA9988776655","availableMileage":48200,"expireList":[{"expireDate":"2026-12-31","expireMileage":3100}]}"#
        let schema = AirlineMileageAPIClient.summarizeJSONSchema(from: sampleJSON)
        #expect(schema.contains("availableMileage"))
        #expect(schema.contains("expireMileage"))
        #expect(!schema.contains("CA9988776655"))
        #expect(!schema.contains("48200"))
        #expect(!schema.contains("3100"))

        // Auth-expired JSON detector catches standard airline login-expired errors cleanly.
        #expect(AirlineMileageAPIClient.isAuthExpiredJSONResponse(#"{"code":401,"msg":"登录已过期，请重新登录"}"#) == true)
        #expect(AirlineMileageAPIClient.isAuthExpiredJSONResponse(sampleJSON) == false)

        // Direct URLSession mock test via custom URLProtocol verifying both success and 401 token-expired outcomes.
        final class MockMileageURLProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var statusCode: Int = 200
            nonisolated(unsafe) static var responseBody: String = ""
            nonisolated(unsafe) static var lastCapturedCookieHeader: String?
            nonisolated(unsafe) static var lastCapturedAuthHeader: String?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.lastCapturedCookieHeader = request.value(forHTTPHeaderField: "Cookie")
                Self.lastCapturedAuthHeader = request.value(forHTTPHeaderField: "Authorization")
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: Self.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Self.responseBody.data(using: .utf8) ?? Data())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockMileageURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let account = MileageAccount(issuerName: "中国国航", programName: "凤凰知音")

        MockMileageURLProtocol.statusCode = 200
        MockMileageURLProtocol.responseBody = sampleJSON
        let okOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: account,
            credentialOverride: cred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        #expect(MockMileageURLProtocol.lastCapturedCookieHeader == "SESSION=secret_token_xyz")
        #expect(MockMileageURLProtocol.lastCapturedAuthHeader == "Bearer secret_jwt_123")
        if case .success(let snap, let count, _) = okOutcome {
            #expect(count == 1)
            #expect(snap.availableBalance == 48_200)
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches.first?.milesAmount == 3100)
        } else {
            Issue.record("Expected direct API refresh success, got \(okOutcome)")
        }

        MockMileageURLProtocol.statusCode = 401
        MockMileageURLProtocol.responseBody = #"{"msg":"unauthorized"}"#
        let expiredOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: account,
            credentialOverride: cred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .tokenExpired = expiredOutcome {
            // Expected!
        } else {
            Issue.record("Expected tokenExpired on HTTP 401, got \(expiredOutcome)")
        }
    }

    @Test("Multi-tier airline segment & mileage campaigns extract cleanly, format as 航段/里程, and surface via observeActiveAirlineCampaigns")
    func airlineCampaignTiersFormattingAndObservation() async throws {
        // 1. Multi-tier flight-segment challenge rewarding miles, elite segments, and cash.
        let segmentCampaignText = "【中国国航】金秋飞行挑战：活动期内飞满2个航段赠1000里程，飞满4个航段赠2个定级航段，飞满6个航段返200元现金。"
        let segmentTiers = OfferCampaignParser.extractDeterministicCampaignTiers(from: segmentCampaignText)
        #expect(segmentTiers.count == 3)
        #expect(segmentTiers.map(\.targetValue) == [2, 4, 6])
        let segmentTarget = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(from: segmentCampaignText))
        #expect(segmentTarget.unit == .count)
        #expect(segmentTarget.targetValue == 6)
        #expect(segmentTarget.isMultiTierMax == true)

        // 2. Multi-tier mileage accumulation challenge.
        let milesCampaignText = "【中国东方航空】定级里程加赠：累计满5000定级里程赠2000里程，累计满1万定级里程赠5000里程。"
        let milesTiers = OfferCampaignParser.extractDeterministicCampaignTiers(from: milesCampaignText)
        #expect(milesTiers.count == 2)
        #expect(milesTiers.map(\.targetValue) == [5000, 10_000])
        let milesTarget = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(from: milesCampaignText))
        #expect(milesTarget.unit == .points)
        #expect(milesTarget.targetValue == 10_000)

        // 3. Domain-aware formatting preserves bank wording ("笔") while rendering airline goals as "航段" and "里程".
        #expect(ProgressUnit.count.format(4, domain: .airline) == "4 航段")
        #expect(ProgressUnit.count.format(4, domain: .bank) == "4 笔")
        #expect(ProgressUnit.points.format(5000, domain: .airline) == "5000 里程")
        #expect(ProgressUnit.points.format(5000, domain: .bank) == "5000 里程/分")

        // 4. observeActiveAirlineCampaigns returns active `.airline` campaigns and excludes non-airline campaigns.
        let (repo, dir) = try makeTempRepository(label: "airline-campaigns-obs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let airlineDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .oneTime,
                progressUnit: .count,
                currentValue: 2,
                targetValue: 6,
                tiers: segmentTiers,
                rewardDescription: "最高返200元现金+里程"
            ),
            issuerName: "中国国航",
            domain: .airline,
            title: "国航金秋飞行挑战",
            benefitSummary: "满6航段返200元现金",
            lifecycle: .campaign(.inProgress)
        )
        let bankDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, currentValue: 1000, targetValue: 5000, rewardDescription: "¥50"),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费达标",
            benefitSummary: "满5000返50",
            lifecycle: .campaign(.inProgress)
        )
        _ = try await repo.upsertLocalDeal(airlineDeal)
        _ = try await repo.upsertLocalDeal(bankDeal)

        var iter = repo.observeActiveAirlineCampaigns().makeAsyncIterator()
        let observed = try #require(try await iter.next())
        #expect(observed.count == 1)
        #expect(observed.first?.id == airlineDeal.id)
        #expect(observed.first?.progressSummaryText == "2 航段 / 6 航段")
    }

    @Test("Cloud/oMLX mileage fallback schema, Gemini conversion, and deterministic-preserving merge guardrails")
    func testCloudMileageSchemaAndMergeGuardrails() throws {
        // 1. JSON schema has non-empty descriptions for all required fields and converts cleanly to Gemini OpenAPI subset.
        let schema = CloudJSONSchemaSpec.mileageSnapshot()
        let props = try #require(schema["properties"] as? [String: Any])
        let required = try #require(schema["required"] as? [String])
        #expect(Set(required) == ["availableBalance", "qualifyingSegments", "qualifyingMiles", "tierName", "expiringBatches", "summaryNote"])
        for field in required {
            let prop = try #require(props[field] as? [String: Any])
            let desc = prop["description"] as? String ?? ""
            #expect(!desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        let gem = CloudJSONSchemaSpec.toGeminiSchema(schema)
        #expect(gem["additionalProperties"] == nil)
        let gemProps = try #require(gem["properties"] as? [String: Any])
        let gemBalance = try #require(gemProps["availableBalance"] as? [String: Any])
        #expect(gemBalance["type"] as? String == "number")
        #expect(gemBalance["nullable"] as? Bool == true)

        // 2. Merge fills missing fields from Cloud/oMLX AI while rejecting out-of-range hallucinations
        //    and preserving already-verified deterministic values.
        let partialDeterministic = ParsedMileageSnapshot(
            issuerName: "中国国航",
            tierName: nil,
            availableBalance: nil,
            expiringBatches: [],
            summaryNote: ""
        )
        let filled = MileageSnapshotAI.mergeMileageSnapshot(
            deterministic: partialDeterministic,
            availableBalance: 42_680,
            tierName: "金卡",
            expiringBatches: ["2026-12-31:3,200", "2027-06-30:5500", "bad-row", "2027-01-01:-100"],
            summaryNote: "当前可用 42,680 公里，2 笔即将过期"
        )
        #expect(filled.availableBalance == 42_680)
        #expect(filled.tierName == "金卡")
        #expect(filled.expiringBatches.count == 2)
        #expect(filled.expiringBatches[0].milesAmount == 3200)
        #expect(filled.expiringBatches[1].milesAmount == 5500)
        #expect(filled.summaryNote == "当前可用 42,680 公里，2 笔即将过期")

        // Deterministic balance & tier are never overwritten by AI fallback, and absurd balances are dropped.
        let verifiedDeterministic = ParsedMileageSnapshot(
            issuerName: "中国东方航空",
            tierName: "银卡",
            availableBalance: 18_000,
            expiringBatches: [],
            summaryNote: ""
        )
        let preserved = MileageSnapshotAI.mergeMileageSnapshot(
            deterministic: verifiedDeterministic,
            availableBalance: 999_999_999,
            tierName: "白金卡",
            expiringBatches: ["2026-12-31:1200"],
            summaryNote: "补全到期批次"
        )
        #expect(preserved.availableBalance == 18_000)
        #expect(preserved.tierName == "银卡")
        #expect(preserved.expiringBatches.count == 1)
        #expect(preserved.expiringBatches[0].milesAmount == 1200)
    }

    @Test("Domain allowlist enforces two-label public suffixes (ANA ana.co.jp), expiry parser handles compact/ISO/epoch dates, and generic JSON prioritizes spendable balance")
    func testDomainAllowlistDateFormatsAndBalancePriority() throws {
        // 1. ANA domain allowlist must allow ana.co.jp and reject unrelated .co.jp domains.
        #expect(AirlineMileageAPIClient.allowedRootDomains(for: "全日空") == ["ana.co.jp"])
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(try #require(URL(string: "https://www.ana.co.jp/amc/api/balance")), for: "全日空") == true)
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(try #require(URL(string: "https://evil.co.jp/api/balance")), for: "全日空") == false)
        #expect(AirlineMileageAdapterRegistry.registrableRootDomain(forHost: "member.jal.co.jp") == "jal.co.jp")
        #expect(AirlineMileageAdapterRegistry.registrableRootDomain(forHost: "ffp.airchina.com.cn") == "airchina.com.cn")
        #expect(AirlineMileageAdapterRegistry.registrableRootDomain(forHost: "co.jp") == nil)

        // 2. Expiry date parser supports compact YYYYMMDD / YYYYMM, datetime, ISO-8601, Unix seconds & ms, and rejects invalid dates.
        let cal = CampaignCalendar.isoCalendar()
        let compactFull = try #require(AirlineMileageSMSExtractor.parseExpiryDate("20261231"))
        #expect(cal.dateComponents([.year, .month, .day], from: compactFull) == DateComponents(year: 2026, month: 12, day: 31))

        let compactYM = try #require(AirlineMileageSMSExtractor.parseExpiryDate("202702"))
        #expect(cal.dateComponents([.year, .month, .day], from: compactYM) == DateComponents(year: 2027, month: 2, day: 28))

        let withTime = try #require(AirlineMileageSMSExtractor.parseExpiryDate("2026-12-31 23:59:59"))
        #expect(cal.dateComponents([.year, .month, .day], from: withTime) == DateComponents(year: 2026, month: 12, day: 31))

        let iso = try #require(AirlineMileageSMSExtractor.parseExpiryDate("2027-06-30T16:00:00.000+08:00"))
        #expect(cal.dateComponents([.year, .month, .day], from: iso) == DateComponents(year: 2027, month: 6, day: 30))

        // 2026-12-31T00:00:00Z = 1798675200
        let epochSec = try #require(AirlineMileageSMSExtractor.parseExpiryDate(fromValue: 1_798_675_200))
        #expect(cal.dateComponents([.year, .month, .day], from: epochSec) == DateComponents(year: 2026, month: 12, day: 31))
        let epochMs = try #require(AirlineMileageSMSExtractor.parseExpiryDate(fromValue: 1_798_675_200_000 as Double))
        #expect(cal.dateComponents([.year, .month, .day], from: epochMs) == DateComponents(year: 2026, month: 12, day: 31))

        // Invalid calendar dates (Feb 30) and out-of-range epochs must return nil.
        #expect(AirlineMileageSMSExtractor.parseExpiryDate("2026-02-30") == nil)
        #expect(AirlineMileageSMSExtractor.parseExpiryDate("20260230") == nil)
        #expect(AirlineMileageSMSExtractor.parseExpiryDate(fromValue: 12345) == nil)

        // JSONP unwrapping
        #expect(AirlineMileageSMSExtractor.unwrapJSONP(#"callback({"isLogin":true,"mileageBlance":8800});"#) == #"{"isLogin":true,"mileageBlance":8800}"#)

        // 3. Generic JSON parser prioritizes spendable balance over larger lifetime/qualifying/frozen figures.
        let noisyJSON = """
        {
          "totalLifetimeMileage": 950000,
          "cumulativeMileage": 620000,
          "qualifyingMileage": 80000,
          "freezePoint": 5000,
          "usablePoint": 12800
        }
        """
        let snap = AirlineMileageSMSExtractor.parseTextSnapshot("", interceptedJSONBlobs: [noisyJSON], defaultIssuer: "厦门航空")
        #expect(snap.availableBalance == 12_800)
    }

    @Test("Per-airline adapters parse official CA/MU/CZ/HO portal schemas, inject dynamic headers, supplement defaults, and detect airline auth expiry")
    func testFourDomesticAirlineAdaptersEndToEnd() async throws {
        let refDate = try #require(CampaignCalendar.isoCalendar().date(from: DateComponents(year: 2026, month: 12, day: 13)))

        // --- 1. Air China (CA): official `mileageBlance` typo + `mileageExpiring` + `yuanEMemberLabel` + JSONP auth expiry ---
        let caLoginInfoJSON = """
        {
          "status": "1",
          "body": {
            "memberNumber": "CA001234568848",
            "mileageBlance": "54200",
            "mileageExpiring": 1800,
            "memberGrade": "GOLD",
            "yuanEMemberLabel": 1
          }
        }
        """
        let caSnap = AirlineMileageAPIClient.parseResponsePayload(
            caLoginInfoJSON,
            for: "中国国航",
            endpointURL: URL(string: "https://ffp.airchina.com.cn/apigateway/user/jsonapi/LoginInfo"),
            referenceDate: refDate
        )
        #expect(caSnap.availableBalance == 54_200)
        #expect(caSnap.tierName == "终身白金卡")
        #expect(caSnap.memberNumberMasked == "****8848")
        #expect(caSnap.expiringBatches.count == 1)
        #expect(caSnap.expiringBatches[0].milesAmount == 1800)
        #expect(AirChinaMileageAdapter().isAuthExpiredResponse(
            statusCode: 200,
            finalURL: URL(string: "https://ffp.airchina.com.cn/app/memberInfo"),
            bodyText: #"callback({"isLogin":false})"#
        ) == true)

        // --- 2. China Eastern (MU): auto-supplemented official endpoints + `remainConumsePoint` typo + perpetual BUYPNT filter ---
        final class MultiAirlineMockProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
            nonisolated(unsafe) static var capturedHeadersByPath: [String: [String: String]] = [:]

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                Self.capturedHeadersByPath[path] = request.allHTTPHeaderFields ?? [:]
                let (code, body) = Self.handler?(request) ?? (404, "{}")
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: code,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body.data(using: .utf8) ?? Data())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MultiAirlineMockProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        // MU credential with ONLY session cookies (no captured endpoints yet) -> adapter supplies defaults!
        let muCred = AirlineAuthSessionCredential(
            issuerName: "中国东方航空",
            cookies: [
                StoredHTTPCookie(name: "com.ceair.cesso", value: "sso_abc", domain: ".ceair.com"),
                StoredHTTPCookie(name: "ceair.login.token", value: "tok_xyz", domain: ".ceair.com")
            ],
            endpoints: []
        )
        #expect(muCred.hasDirectAPIEndpoints == true)
        #expect(muCred.effectiveDirectAPIEndpoints.count == 3)

        MultiAirlineMockProtocol.capturedHeadersByPath = [:]
        MultiAirlineMockProtocol.handler = { req in
            switch req.url?.path {
            case "/mumember/api/memberApi/member/retrieveCalcualteUpgradaPoint":
                return (200, """
                {
                  "resultCode": "A200",
                  "data": {
                    "accountSummaryRes": {
                      "tierCode": "GOL",
                      "remainConumsePoint": 76500,
                      "umPoint": 120000,
                      "pointDetails": [
                        { "pointFlag": "OLD", "points": 2100, "pointExpiryDate": "2026-12-31" }
                      ],
                      "pointSummaryDetails": [
                        { "pointFlag": "OLD", "points": 2100, "pointExpiryDate": "2026-12-31" },
                        { "pointFlag": "NEW", "pointType": "BUYPNT", "points": 5000, "pointExpiryDate": "2099-12-31" },
                        { "pointFlag": "NEW", "pointType": "FLIGHT", "points": 74400, "pointExpiryDate": "2029-11-30" }
                      ]
                    }
                  }
                }
                """)
            case "/mumember/api/memberApi/member/calculateRetain":
                return (200, #"{"resultCode":"A200","data":{"ucPoint":12.5,"upPoint":28000,"umPoint":18500}}"#)
            case "/mumember/api/memberApi/authentication/searchUser":
                return (200, #"{"resultCode":"A200","data":{"ffpNo":"612345679012","tier":"GOL"}}"#)
            default:
                return (404, "{}")
            }
        }
        let muOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "中国东方航空"),
            credentialOverride: muCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .success(let snap, let count, _) = muOutcome {
            #expect(count == 3)
            #expect(snap.availableBalance == 76_500)
            #expect(snap.qualifyingSegments == 12.5)
            #expect(snap.qualifyingMiles == 28_000)
            #expect(snap.tierName == "金卡")
            #expect(snap.memberNumberMasked == "****9012")
            // 2100 OLD (not double-counted) + 74400 NEW (BUYPNT perpetual filtered out) = 2 batches
            #expect(snap.expiringBatches.count == 2)
            #expect(snap.expiringBatches[0].milesAmount == 2100)
            #expect(snap.expiringBatches[1].milesAmount == 74_400)
        } else {
            Issue.record("Expected MU adapter refresh success, got \(muOutcome)")
        }

        // --- 3. China Southern (CZ): auto-supplemented endpoints + SKYPEARL-CSRF header reflection + `usefulMileage`, `currentUpgradeSegment`, `periodEndDate` + code "11" expiry ---
        let czCred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [
                StoredHTTPCookie(name: "cs1246643sso", value: "cz_sso_1", domain: ".csair.com"),
                StoredHTTPCookie(name: "SKYPEARL-CSRF", value: "csrf_9988", domain: "skypearl.csair.com")
            ],
            endpoints: []
        )
        #expect(czCred.effectiveDirectAPIEndpoints.count == 2)

        MultiAirlineMockProtocol.capturedHeadersByPath = [:]
        MultiAirlineMockProtocol.handler = { req in
            switch req.url?.path {
            case "/skypearl/common/top":
                return (200, """
                {
                  "code": "00",
                  "data": {
                    "memberNo": "001234563344",
                    "tierType": "YK",
                    "loyaltyType": "PT",
                    "memberAccrualInfo": {
                      "usefulMileage": 38900,
                      "currentUpgradeSegment": 18,
                      "currentUpgradeMileage": 42500
                    }
                  }
                }
                """)
            case "/skypearl/mileage/manage/query":
                return (200, """
                {
                  "code": "00",
                  "data": {
                    "periodDataList": [
                      { "periodEndDate": "2026-12-31", "expiringAmount": 4100, "reason": "" },
                      { "periodEndDate": "2027-03-31", "expiringAmount": 0, "reason": "" }
                    ]
                  }
                }
                """)
            default:
                return (404, "{}")
            }
        }
        let czOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "中国南方航空"),
            credentialOverride: czCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        #expect(MultiAirlineMockProtocol.capturedHeadersByPath["/skypearl/common/top"]?["SKYPEARL-CSRF"] == "csrf_9988")
        if case .success(let snap, _, _) = czOutcome {
            #expect(snap.availableBalance == 38_900)
            #expect(snap.qualifyingSegments == 18)
            #expect(snap.qualifyingMiles == 42_500)
            #expect(snap.tierName == "银卡")
            #expect(snap.memberNumberMasked == "****3344")
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 4100)
        } else {
            Issue.record("Expected CZ adapter refresh success, got \(czOutcome)")
        }

        // CZ code "11" must report `.tokenExpired`.
        MultiAirlineMockProtocol.handler = { _ in (200, #"{"code":"11","msg":"no login"}"#) }
        let czExpired = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "中国南方航空"),
            credentialOverride: czCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .tokenExpired = czExpired {} else {
            Issue.record("Expected CZ code 11 to trigger .tokenExpired, got \(czExpired)")
        }

        // --- 4. Juneyao Air (HO): `usablePoint` + `expiringRecords` + `toQuerySegmentDetail` (`segment`) + `ChannelNo` header + `INVALID_TOKEN` expiry ---
        let hoCred = AirlineAuthSessionCredential(
            issuerName: "吉祥航空",
            cookies: [StoredHTTPCookie(name: "HO_SESSION", value: "ho_sess_1", domain: ".juneyaoair.com")],
            authHeaders: ["BlackBox": "td_bb_123"],
            endpoints: []
        )
        #expect(hoCred.effectiveDirectAPIEndpoints.count == 5)

        MultiAirlineMockProtocol.capturedHeadersByPath = [:]
        MultiAirlineMockProtocol.handler = { req in
            switch req.url?.path {
            case "/api/accountbff/toQueryMemberRemainScore":
                return (200, #"{"code":"SUCCESS","data":{"usablePoint":2460,"freezePoint":9999}}"#)
            case "/api/accountbff/toCatchExpiringScore":
                return (200, #"{"code":"SUCCESS","data":{"totalExpiringMiles":320,"expiringRecords":[{"miles":320,"expireDate":"2026-12-31"}]}}"#)
            case "/api/accountbff/toQuerySegmentDetail":
                return (200, #"{"code":"SUCCESS","data":{"segment":9}}"#)
            case "/api/user/accountLevelDetail":
                return (200, #"{"code":"SUCCESS","data":{"proGradeInfo":{"gradingSegment":9,"proSegment":15},"upGradeInfo":{"nextLevelSegment":20}}}"#)
            case "/api/user/accountBasicInfo":
                return (200, #"{"code":"SUCCESS","data":{"ffpCardNo":"HO99887766","ffpLevelDesc":"金","ffpStarLevel":4}}"#)
            default:
                return (404, "{}")
            }
        }
        let hoOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "吉祥航空"),
            credentialOverride: hoCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        #expect(MultiAirlineMockProtocol.capturedHeadersByPath["/api/accountbff/toQueryMemberRemainScore"]?["ChannelNo"] == "B2C")
        if case .success(let snap, let count, _) = hoOutcome {
            #expect(count == 5)
            #expect(snap.availableBalance == 2460)
            #expect(snap.qualifyingSegments == 9)
            #expect(snap.tierName == "金卡")
            #expect(snap.memberNumberMasked == "****7766")
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 320)
        } else {
            Issue.record("Expected HO adapter refresh success, got \(hoOutcome)")
        }

        // HO `INVALID_TOKEN` must report `.tokenExpired`.
        MultiAirlineMockProtocol.handler = { _ in (200, #"{"code":"INVALID_TOKEN","msg":"expired"}"#) }
        let hoExpired = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "吉祥航空"),
            credentialOverride: hoCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .tokenExpired = hoExpired {} else {
            Issue.record("Expected HO INVALID_TOKEN to trigger .tokenExpired, got \(hoExpired)")
        }
    }

    @Test("Hainan, Xiamen, Cathay Pacific, and ANA adapters parse live portal schemas and scheduled refresh throttling works")
    func testSecondaryFourAirlineAdaptersAndScheduledRefresh() async throws {
        let refDate = try #require(CampaignCalendar.isoCalendar().date(from: DateComponents(year: 2026, month: 12, day: 13)))

        final class SecondaryMockProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let (code, body) = Self.handler?(request) ?? (404, "{}")
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: code,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body.data(using: .utf8) ?? Data())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SecondaryMockProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        // --- 1. Hainan Airlines (HU): `loadUserLogin` with nested JSON-string `member` + `state == 0` expiry ---
        let huCred = AirlineAuthSessionCredential(
            issuerName: "海南航空",
            cookies: [StoredHTTPCookie(name: "JSESSIONID", value: "hu_sess", domain: "ffp.hnair.com")],
            endpoints: []
        )
        #expect(huCred.effectiveDirectAPIEndpoints.count == 1)

        SecondaryMockProtocol.handler = { req in
            if req.url?.path == "/FFPClub/calculator/loadUserLogin" {
                return (200, #"{"state":1,"member":"{\"CID\":\"HU001234567788\",\"grade\":\"金卡\",\"points\":29500,\"expDate\":\"2028-06-30\"}"}"#)
            }
            return (404, "{}")
        }
        let huOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "海南航空"),
            credentialOverride: huCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .success(let snap, _, _) = huOutcome {
            #expect(snap.availableBalance == 29_500)
            #expect(snap.tierName == "金卡")
            #expect(snap.memberNumberMasked == "****7788")
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 29_500)
        } else {
            Issue.record("Expected HU adapter refresh success, got \(huOutcome)")
        }

        SecondaryMockProtocol.handler = { _ in (200, #"{"state":0,"member":""}"#) }
        let huExpired = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "海南航空"),
            credentialOverride: huCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .tokenExpired = huExpired {} else {
            Issue.record("Expected HU state==0 to trigger .tokenExpired, got \(huExpired)")
        }

        // --- 2. Xiamen Air (MF): `queryAnnualCumulative` (`generalBalance`) + `queryPointValidDateList` + `egretClub/my/egret/info` + `user/mem/info` ---
        let mfCred = AirlineAuthSessionCredential(
            issuerName: "厦门航空",
            cookies: [StoredHTTPCookie(name: "MF_TOKEN", value: "mf_tok", domain: ".xiamenair.com")],
            endpoints: []
        )
        #expect(mfCred.effectiveDirectAPIEndpoints.count == 4)

        SecondaryMockProtocol.handler = { req in
            switch req.url?.path {
            case "/user/points/queryAnnualCumulative":
                return (200, #"{"code":0,"result":{"generalBalance":41200,"expiringPoint":1500,"expiringDate":"2026-12-31"}}"#)
            case "/user/points/queryPointValidDateList":
                return (200, #"{"code":0,"result":[{"validDate":"2026-12-31","balance":1500},{"validDate":"2027-06-30","balance":6200}]}"#)
            case "/user/egretClub/my/egret/info":
                return (200, #"{"code":0,"result":{"memberDetail":{"grdType":"银卡","thisYearRatingPoints":16800,"flightSegment":7}}}"#)
            case "/user/mem/info":
                return (200, #"{"code":0,"result":{"cardNo":"MF8800112233","cardLevelName":"银卡"}}"#)
            default:
                return (404, "{}")
            }
        }
        let mfOutcome = await AirlineMileageAPIClient.refreshDirectly(
            for: MileageAccount(issuerName: "厦门航空"),
            credentialOverride: mfCred,
            session: mockSession,
            persistUpdatedCookies: false
        )
        if case .success(let snap, let count, _) = mfOutcome {
            #expect(count == 4)
            #expect(snap.availableBalance == 41_200)
            #expect(snap.qualifyingSegments == 7)
            #expect(snap.qualifyingMiles == 16_800)
            #expect(snap.tierName == "银卡")
            #expect(snap.memberNumberMasked == "****2233")
            #expect(snap.expiringBatches.count == 2)
            #expect(snap.expiringBatches[0].milesAmount == 1500)
            #expect(snap.expiringBatches[1].milesAmount == 6200)
        } else {
            Issue.record("Expected MF adapter refresh success, got \(mfOutcome)")
        }

        // --- 3. Cathay Pacific (CX): `asiaMiles` + `clubPoints` + `lifeStatusSectors` + expiry ---
        let cxProfileJSON = #"{"data":{"profile":{"membershipNumber":"1760123456","asiaMiles":88500,"clubPoints":420,"tierCode":"SL"}}}"#
        let cxProfileSnap = AirlineMileageAPIClient.parseResponsePayload(cxProfileJSON, for: "国泰航空", referenceDate: refDate)
        #expect(cxProfileSnap.availableBalance == 88_500)
        #expect(cxProfileSnap.qualifyingMiles == 420)
        #expect(cxProfileSnap.tierName == "银卡")
        #expect(cxProfileSnap.memberNumberMasked == "****3456")

        let cxDetailsJSON = """
        {
          "lifeStatusSectors": 14,
          "awardMilesExpiryInfo": {
            "firstExpiryDate": "2027-03-31",
            "firstExpiryMiles": 4000,
            "secondExpiryDate": "2027-09-30",
            "secondExpiryMiles": 0
          },
          "activityBucketInfo": {
            "expiryDate": "2028-05-31",
            "expiryMiles": 84500
          }
        }
        """
        let cxDetailsSnap = AirlineMileageAPIClient.parseResponsePayload(cxDetailsJSON, for: "国泰航空", referenceDate: refDate)
        #expect(cxDetailsSnap.qualifyingSegments == 14)
        #expect(cxDetailsSnap.expiringBatches.count == 2)
        #expect(cxDetailsSnap.expiringBatches[0].milesAmount == 4000)
        #expect(cxDetailsSnap.expiringBatches[1].milesAmount == 84_500)
        #expect(CathayPacificMileageAdapter().isAuthExpiredResponse(
            statusCode: 200,
            finalURL: nil,
            bodyText: #"{"errors":[{"code":"401","message":"Session expired"}]}"#
        ) == true)

        // --- 4. ANA: `amcmember/api/v1/member` (`mileBalance`, `flightCount`, `premiumPoints`) + `client_id` header allowlist + `loginStatus == "3"` ---
        let sanitizedANAHeaders = AirlineMileageAPIClient.sanitizeCapturedHeaders([
            "client_id": "cid_123",
            "client_secret": "csec_456",
            "Cookie": "must_be_dropped"
        ])
        #expect(sanitizedANAHeaders["client_id"] == "cid_123")
        #expect(sanitizedANAHeaders["client_secret"] == "csec_456")
        #expect(sanitizedANAHeaders["Cookie"] == nil)

        let anaJSON = """
        {
          "loginStatus": "1",
          "data": {
            "member": {
              "amcNumber": "3123456789",
              "serviceStatus": "PLT",
              "mileBalance": 63200,
              "flightCount": 11,
              "premiumPoints": 52000,
              "skyCoin": 15000,
              "expiringMilesList": [
                { "expireMonth": "202703", "expiringMiles": 3400 }
              ]
            }
          }
        }
        """
        let anaSnap = AirlineMileageAPIClient.parseResponsePayload(
            anaJSON,
            for: "全日空",
            endpointURL: URL(string: "https://www.ana.co.jp/amcmember/api/v1/member"),
            referenceDate: refDate
        )
        #expect(anaSnap.availableBalance == 63_200)
        #expect(anaSnap.qualifyingSegments == 11)
        #expect(anaSnap.qualifyingMiles == 52_000)
        #expect(anaSnap.tierName == "白金卡")
        #expect(anaSnap.memberNumberMasked == "****6789")
        #expect(anaSnap.expiringBatches.count == 1)
        #expect(anaSnap.expiringBatches[0].milesAmount == 3400)
        #expect(ANAMileageAdapter().isAuthExpiredResponse(
            statusCode: 200,
            finalURL: nil,
            bodyText: #"{"loginStatus":"3"}"#
        ) == true)

        // --- 5. Text/OCR qualifying segment extraction + GRDB v9 persistence + CloudKit E2EE round-trip ---
        let ocrSnap = AirlineMileageSMSExtractor.parseTextSnapshot(
            "中国国航 凤凰知音白金卡 当前可用里程 58,200 公里，定级航段：14.5 航段，定级里程 36,000 公里",
            defaultIssuer: "中国国航",
            referenceDate: refDate
        )
        #expect(ocrSnap.availableBalance == 58_200)
        #expect(ocrSnap.qualifyingSegments == 14.5)
        #expect(ocrSnap.qualifyingMiles == 36_000)

        let (repo, dir) = try makeTempRepository(label: "segments-v9")
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try await repo.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        let accID = try #require(seeded.first?.id)
        let saved = try await repo.appendMileageCheckpoint(
            accountID: accID,
            balance: 58_200,
            asOf: refDate,
            source: .webview,
            qualifyingSegments: 14.5,
            qualifyingMiles: 36_000
        )
        #expect(saved.qualifyingSegments == 14.5)
        #expect(saved.qualifyingMiles == 36_000)
        #expect(saved.formattedSegments() == "14.5 航段")

        let ck = try MileageRecordCodec.encode(account: saved, existingSystemFields: nil)
        let decoded = try MileageRecordCodec.decode(record: ck)
        #expect(decoded.qualifyingSegments == 14.5)
        #expect(decoded.qualifyingMiles == 36_000)

        let segOnlyUpdated = try await repo.updateMileageQualification(
            accountID: accID,
            qualifyingSegments: 16,
            qualifyingMiles: 40_000,
            source: .webview
        )
        #expect(segOnlyUpdated.qualifyingSegments == 16)
        #expect(segOnlyUpdated.formattedSegments() == "16 航段")

        // --- 5. Scheduled auto-refresh throttling & batch summary formatting ---
        var schedCred = huCred
        schedCred.lastDirectRefreshAt = nil
        #expect(AirlineMileageAPIClient.isDueForScheduledRefresh(credential: schedCred, intervalHours: 6, now: refDate) == true)
        schedCred.lastDirectRefreshAt = refDate.addingTimeInterval(-2 * 3600)
        #expect(AirlineMileageAPIClient.isDueForScheduledRefresh(credential: schedCred, intervalHours: 6, now: refDate) == false)
        schedCred.lastDirectRefreshAt = refDate.addingTimeInterval(-7 * 3600)
        #expect(AirlineMileageAPIClient.isDueForScheduledRefresh(credential: schedCred, intervalHours: 6, now: refDate) == true)

        let summary = MileageBatchRefreshSummary(attemptedCount: 4, succeededCount: 3, expiredCount: 1, failedCount: 0, skippedCount: 0)
        #expect(summary.toastSummary.contains("成功刷新 3 家"))
        #expect(summary.toastSummary.contains("1 家需重新登录"))

        let defaultSettings = AppSettings()
        #expect(defaultSettings.mileageAutoRefreshEnabled == true)
        #expect(defaultSettings.clampedMileageAutoRefreshIntervalHours == 6)
    }
}
