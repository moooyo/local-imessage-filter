import DealRadarCore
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

        // 4. WidgetSnapshot includes mileage totals, 90-day expiring count, and top accounts, and round-trips JSON.
        let snapshot = WidgetSnapshotStore.buildSnapshot(from: [], mileageAccounts: [mergedOnIOS], now: now)
        #expect(abs(snapshot.totalTrackedMiles - 43_200) < 0.001)
        #expect(abs(snapshot.mileageExpiringWithin90Days - 3500) < 0.001)
        #expect(snapshot.topMileageAccounts.count == 1)
        #expect(snapshot.topMileageAccounts[0].issuerName == "中国国航")
        #expect(snapshot.topMileageAccounts[0].nextExpiryDays == 40)

        let snapURL = iosDir.appendingPathComponent("widget-snapshot.json")
        try WidgetSnapshotStore.write(snapshot, to: snapURL)
        let restored = try #require(WidgetSnapshotStore.read(from: snapURL))
        #expect(restored == snapshot)
    }
}
