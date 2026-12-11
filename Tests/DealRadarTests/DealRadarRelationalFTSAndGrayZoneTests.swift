import Foundation
import SQLite3
import Testing
@testable import DealRadar

@Suite("DealRadar Relational SQLite, FTS5 & Gray-Zone Dedup Tests")
struct DealRadarRelationalFTSAndGrayZoneTests {

    @Test("Relational SQLite persists child tables, supports indexed queryDeals, and cascades on delete")
    func relationalTablesAndIndexedQueries() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-rel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("rel.sqlite")
        let db = try DatabaseService(databaseURL: dbURL)

        let campaignID = UUID()
        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "50元刷卡金",
                progressEvents: [
                    CampaignProgressEvent.checkpoint(
                        dealID: campaignID,
                        periodKey: CampaignCalendar.periodKey(for: .monthly, date: Date()),
                        authoritativeValue: 12_000,
                        origin: .manualCheckpoint,
                        note: "周末消费",
                        sourceLabel: "手动更新",
                        hlcTimestamp: "0000000001-0000-mac"
                    )
                ]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷满2万返50",
            benefitSummary: "满2万返50元刷卡金",
            actionEntries: [
                ActionEntry(kind: .link, label: "活动链接", value: "https://cmbchina.com/m2026")
            ],
            lifecycle: .campaign(.inProgress),
            rawText: "招商银行月月刷累计消费满20000元返50元刷卡金"
        )
        let airlineReward = DealItem(
            offerKind: .reward,
            issuerName: "中国国航",
            domain: .airline,
            title: "国航里程即将到期提醒",
            benefitSummary: "12000里程本月底过期",
            actionEntries: [
                ActionEntry(kind: .couponCode, label: "优惠码", value: "CA2026MILE")
            ],
            lifecycle: .reward(.available),
            rawText: "中国国航凤凰知音12000里程即将到期，请及时兑换"
        )

        try db.upsertDeal(campaign)
        try db.upsertDeal(airlineReward)

        let bankCampaigns = try db.queryDeals(domain: .bank, issuerName: "招商银行", lifecycle: .campaign(.inProgress), offerKind: .campaign)
        #expect(bankCampaigns.count == 1)
        #expect(bankCampaigns.first?.id == campaign.id)

        let airlineRewards = try db.queryDeals(domain: .airline, offerKind: .reward)
        #expect(airlineRewards.count == 1)
        #expect(airlineRewards.first?.id == airlineReward.id)

        // Verify FTS5 trigram search (>=3 chars) and short query fallback (1-2 chars).
        #expect(db.searchDealIDs(query: "招商银行") == [campaign.id])
        #expect(db.searchDealIDs(query: "CA2026MILE") == [airlineReward.id])
        #expect(db.searchDealIDs(query: "刷卡金") == [campaign.id])
        #expect(db.searchDealIDs(query: "国航") == [airlineReward.id])
        #expect(db.searchDealIDs(query: "招行") == [campaign.id])

        // Delete campaign and confirm FTS5 + child rows are cleaned up cleanly.
        try db.deleteDeal(id: campaign.id)
        #expect(db.searchDealIDs(query: "招商银行").isEmpty)
        #expect(try db.queryDeals(domain: .bank).isEmpty)
    }

    @Test("Schema v2 to v3 migration preserves existing deals and backfills relational columns & FTS5")
    func v2ToV3MigrationPreservesData() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("legacy.sqlite")
        let legacyDeal = DealItem(
            offerKind: .reward,
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业5元微信立减金",
            benefitSummary: "5元立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "CIB555")],
            rawText: "兴业银行赠您5元微信立减金券码 CIB555"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(legacyDeal)

        // Seed a v2 database without relational columns or deals_fts.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let v2SQL = """
        CREATE TABLE deals (id TEXT PRIMARY KEY, discovered_at REAL NOT NULL, status TEXT NOT NULL, source_message_id TEXT, content_hash TEXT, payload BLOB NOT NULL);
        CREATE TABLE scan_logs (id TEXT PRIMARY KEY, timestamp REAL NOT NULL, outcome TEXT NOT NULL, source_message_id TEXT, content_hash TEXT, payload BLOB NOT NULL);
        CREATE TABLE kv_store (key TEXT PRIMARY KEY, value BLOB NOT NULL);
        INSERT INTO kv_store (key, value) VALUES ('schema_version', X'32');
        """
        #expect(sqlite3_exec(rawDB, v2SQL, nil, nil, nil) == SQLITE_OK)

        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(rawDB, "INSERT INTO deals (id, discovered_at, status, source_message_id, content_hash, payload) VALUES (?1, ?2, ?3, NULL, '', ?4);", -1, &stmt, nil) == SQLITE_OK)
        sqlite3_bind_text(stmt, 1, legacyDeal.id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_double(stmt, 2, legacyDeal.discoveredAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, "unused", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        _ = payload.withUnsafeBytes { buf in
            sqlite3_bind_blob(stmt, 4, buf.baseAddress, Int32(payload.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
        sqlite3_finalize(stmt)
        sqlite3_close(rawDB)

        // Open with DatabaseService -> triggers v2 -> v3 migration + backfill.
        let migrated = try DatabaseService(databaseURL: dbURL)
        let loaded = try migrated.loadAllDeals()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == legacyDeal.id)

        // Verify relational column query and FTS5 index were backfilled!
        let byIssuer = try migrated.queryDeals(domain: .bank, issuerName: "兴业银行")
        #expect(byIssuer.count == 1)
        #expect(migrated.searchDealIDs(query: "CIB555") == [legacyDeal.id])
        #expect(migrated.searchDealIDs(query: "微信立减金") == [legacyDeal.id])
    }

    @Test("Gray-zone candidate finder surfaces cross-channel same-issuer offers while excluding distinct codes")
    func grayZoneCandidateDetection() {
        let now = Date()
        let smsDeal = DealItem(
            offerKind: .campaign,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行信用卡消费达标返50元",
            benefitSummary: "累计消费满2万元返50元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            sourceMessageID: "messages:gz1",
            contentHash: "gz-1",
            rawText: "【招商银行】本月累计消费满2万元即可返50元刷卡金",
            discoveredAt: now
        )
        let wechatPosterDeal = DealItem(
            offerKind: .campaign,
            issuerName: "招行",
            domain: .bank,
            title: "月月刷享50元现金回馈礼遇",
            benefitSummary: "刷卡消费满2万元返50元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            sourceKind: .manualImage,
            contentHash: "gz-2",
            rawText: "微信海报：招行月月刷刷满2万元返50元刷卡金",
            discoveredAt: now
        )

        // Too dissimilar in title for deterministic auto-merge, so findDuplicate returns .unique...
        if case .unique = DeduplicationService.findDuplicate(for: wechatPosterDeal, in: [smsDeal]) {
            // ...and findGrayZoneCandidates catches it for lightweight LLM adjudication.
            let candidates = DeduplicationService.findGrayZoneCandidates(for: wechatPosterDeal, in: [smsDeal])
            #expect(candidates.count == 1)
            #expect(candidates.first?.existing.id == smsDeal.id)
        } else {
            Issue.record("Expected cross-wording offer to fall into gray zone rather than deterministic auto-merge")
        }

        // Distinct coupon codes must NEVER enter the gray zone.
        let voucherA = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业5元微信立减金",
            benefitSummary: "5元微信立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "AAA111")],
            discoveredAt: now
        )
        let voucherB = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业周周领5元立减金",
            benefitSummary: "5元微信立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "BBB222")],
            discoveredAt: now
        )
        #expect(DeduplicationService.findGrayZoneCandidates(for: voucherB, in: [voucherA]).isEmpty)
    }

    @Test("CampaignCycleRecord archives completed periods, tracks cumulative earnings, and exports to Markdown")
    @MainActor
    func campaignCycleLedgerAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-cycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try DatabaseService(databaseURL: tempDir.appendingPathComponent("cycles.sqlite"))
        let store = DealStore(database: db)

        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 20_000,
                targetValue: 20_000,
                rewardDescription: "50元微信立减金",
                periodKey: "2026-11"
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷达标礼",
            benefitSummary: "满2万返50",
            lifecycle: .campaign(.completed)
        )
        store.saveEditedDeal(campaign)

        store.advanceCampaignToNextPeriod(
            campaign.id,
            earnedValueCNY: 50,
            earnedSummary: "50元微信立减金已到账",
            note: "11月达标"
        )

        let updated = try #require(store.deals.first(where: { $0.id == campaign.id }))
        #expect(updated.lifecycle == .campaign(.inProgress))
        #expect(updated.campaign?.currentValue == 0)
        #expect(updated.campaignLifecycle == .inProgress)
        #expect(updated.campaign?.completedCycles.count == 1)
        #expect(updated.campaign?.completedCycles.first?.periodKey == "2026-11")
        #expect(updated.campaign?.completedCycles.first?.earnedValueCNY == 50)
        #expect(store.totalRecordedEarningsCNY == 50)
        #expect(store.completedCyclesCount == 1)

        // Reload from SQLite to verify full round-trip persistence.
        let reloaded = try db.loadAllDeals()
        #expect(reloaded.first?.campaign?.completedCycles.count == 1)
        #expect(reloaded.first?.campaign?.totalRecordedEarningsCNY == 50)

        let markdown = db.exportDealsMarkdown(reloaded)
        #expect(markdown.contains("已归档 1 期"))
        #expect(markdown.contains("¥50.00"))
    }
}
