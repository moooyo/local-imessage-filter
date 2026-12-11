import CoreGraphics
import DealRadarCore
import Foundation
import GRDB
import ImageIO
import SQLite3
import Testing
import UniformTypeIdentifiers

@Suite("DealRadar Phase 1A GRDB Schema, FTS5 & AttachmentStore Tests")
struct DealRadarPhase1AStorageTests {

    private func makeTempDir(prefix: String = "dealradar-p1a") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNGData(
        width: Int,
        height: Int,
        r: UInt8 = 40,
        g: UInt8 = 120,
        b: UInt8 = 220,
        includeGPSMetadata: Bool = false
    ) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255
        }
        let cgImage: CGImage = try pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let image = ctx.makeImage() else {
                throw AttachmentStoreError.invalidImageData
            }
            return image
        }

        let mutable = NSMutableData()
        let uti = includeGPSMetadata ? UTType.jpeg.identifier : UTType.png.identifier
        let dest = try #require(CGImageDestinationCreateWithData(mutable, uti as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if includeGPSMetadata {
            props[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLongitude: 121.4737
            ]
            props[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifUserComment: "SensitiveCameraSerial12345"
            ]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest) == true)
        return mutable as Data
    }

    // MARK: - 1. Schema CHECK Constraints & Safe Upsert

    @Test("Schema CHECK constraints reject mismatched offer_kind/lifecycle_state and malformed progress events")
    func schemaCheckConstraints() throws {
        let dir = try makeTempDir(prefix: "p1a-checks")
        defer { try? FileManager.default.removeItem(at: dir) }

        let container = try DatabaseContainer(databaseURL: dir.appendingPathComponent("test.sqlite"))

        // Mismatched reward with campaign lifecycle_state must fail.
        var invalidReward = DealRow(
            id: UUID(),
            offerKind: "reward",
            domain: "bank",
            issuerName: "招商银行",
            title: "非法状态测试",
            lifecycleState: "in_progress",
            hlcTimestamp: "0000000001-0000-mac"
        )
        #expect(throws: DatabaseError.self) {
            try container.dbPool.write { db in
                try invalidReward.insert(db)
            }
        }

        // Mismatched campaign with reward lifecycle_state must fail.
        var invalidCampaign = DealRow(
            id: UUID(),
            offerKind: "campaign",
            domain: "bank",
            issuerName: "兴业银行",
            title: "非法活动状态",
            lifecycleState: "available",
            hlcTimestamp: "0000000001-0000-mac"
        )
        #expect(throws: DatabaseError.self) {
            try container.dbPool.write { db in
                try invalidCampaign.insert(db)
            }
        }

        // Valid campaign insert succeeds.
        var validCampaign = DealRow(
            id: UUID(),
            offerKind: "campaign",
            domain: "bank",
            issuerName: "兴业银行",
            title: "兴业月月刷",
            lifecycleState: "in_progress",
            hlcTimestamp: "0000000001-0000-mac"
        )
        try container.dbPool.write { db in
            try validCampaign.upsertPreservingRowID(in: db)
        }
        let originalRowID = try #require(validCampaign.ftsRowID)

        // Malformed checkpoint without as_of must fail CHECK.
        let badCheckpoint = CampaignProgressEventRow(
            dealID: validCampaign.id,
            periodKey: "2026-12",
            kind: "checkpoint",
            effectiveAt: Date(),
            asOf: nil,
            signedDelta: nil,
            authoritativeValue: 1000,
            origin: "manual_checkpoint",
            hlcTimestamp: "0000000002-0000-mac"
        )
        #expect(throws: DatabaseError.self) {
            try container.dbPool.write { db in
                try badCheckpoint.insert(db)
            }
        }

        // Malformed delta with authoritative_value must fail CHECK.
        let badDelta = CampaignProgressEventRow(
            dealID: validCampaign.id,
            periodKey: "2026-12",
            kind: "delta",
            effectiveAt: Date(),
            asOf: nil,
            signedDelta: 200,
            authoritativeValue: 500,
            origin: "manual_delta",
            hlcTimestamp: "0000000003-0000-mac"
        )
        #expect(throws: DatabaseError.self) {
            try container.dbPool.write { db in
                try badDelta.insert(db)
            }
        }

        // Valid delta + safe upsertPreservingRowID must NEVER wipe child ledger rows or mutate fts_rowid.
        let goodDelta = CampaignProgressEventRow(
            dealID: validCampaign.id,
            periodKey: "2026-12",
            kind: "delta",
            effectiveAt: Date(),
            signedDelta: 500,
            origin: "auto_transaction_delta",
            hlcTimestamp: "0000000004-0000-mac"
        )
        try container.dbPool.write { db in
            try goodDelta.insert(db)
            validCampaign.title = "兴业月月刷（修订版）"
            validCampaign.ftsRowID = nil // Simulate caller without cached rowid
            try validCampaign.upsertPreservingRowID(in: db)
        }

        #expect(validCampaign.ftsRowID == originalRowID)
        let survivingEvents = try container.dbPool.read { db in
            try CampaignProgressEventRow.fetchCount(db)
        }
        #expect(survivingEvents == 1)

        // Verify SQLite storage classes: UUID is canonical uppercase TEXT, timestamps are numeric REAL.
        try container.dbPool.read { db throws in
            let idType = try String.fetchOne(db, sql: "SELECT typeof(id) FROM deals WHERE id = ?", arguments: [validCampaign.id.uuidString])
            let tsType = try String.fetchOne(db, sql: "SELECT typeof(discovered_at) FROM deals WHERE id = ?", arguments: [validCampaign.id.uuidString])
            #expect(idType == "text")
            #expect(tsType == "real")
        }
    }

    // MARK: - 2. External-Content FTS5 Triggers, Integrity, VACUUM & Query Plan

    @Test("External-content FTS5 triggers propagate action_entries, pass integrity-check after 500 writes, survive VACUUM, and avoid full FTS scans")
    func fts5TriggersIntegrityVacuumAndShortQueryFallback() throws {
        let dir = try makeTempDir(prefix: "p1a-fts")
        defer { try? FileManager.default.removeItem(at: dir) }

        let container = try DatabaseContainer(databaseURL: dir.appendingPathComponent("fts.sqlite"))
        let dealID = UUID()
        let entryID = UUID()

        try container.dbPool.write { db in
            var deal = DealRow(
                id: dealID,
                offerKind: "reward",
                domain: "bank",
                issuerName: "招商银行",
                title: "周三美食立减券",
                benefitSummary: "满100减50元",
                conditionsJSON: #"["仅限掌上生活App领取"]"#,
                conditions: "仅限掌上生活App领取",
                lifecycleState: "available",
                rawText: "【招商银行】周三美食日专属优惠",
                ocrText: "海报识别：星巴克买一送一",
                hlcTimestamp: "0000000010-0000-mac"
            )
            try deal.upsertPreservingRowID(in: db)

            let entry = ActionEntryRow(
                id: entryID,
                dealID: dealID,
                kind: "couponCode",
                label: "兑换码",
                value: "CMB888VIP",
                hlcTimestamp: "0000000011-0000-mac"
            )
            try entry.insert(db)
        }

        // Verify all 7 indexed columns + 1-2 char LIKE fallback.
        try container.dbPool.read { db throws in
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "招商银行") == [dealID.uuidString])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "立减券") == [dealID.uuidString])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "掌上生活") == [dealID.uuidString])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "星巴克") == [dealID.uuidString])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "CMB888VIP") == [dealID.uuidString])
            // 1-2 char CJK queries hit escaped LIKE fallback
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "招行") == [])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "招商") == [dealID.uuidString])
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "券") == [dealID.uuidString])
            // FTS5 operator injection safety
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "NOT \"招商\" OR *").isEmpty)
        }

        // Updating and soft-deleting action_entries updates deals.action_values and deals_fts automatically.
        try container.dbPool.write { db in
            try db.execute(
                sql: "UPDATE action_entries SET value = ? WHERE id = ?",
                arguments: ["CMB999NEW", entryID.uuidString]
            )
        }
        try container.dbPool.read { db throws in
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "CMB888VIP").isEmpty)
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "CMB999NEW") == [dealID.uuidString])
        }

        try container.dbPool.write { db in
            try db.execute(
                sql: "UPDATE action_entries SET is_deleted = 1, attachment_sha256 = NULL WHERE id = ?",
                arguments: [entryID.uuidString]
            )
        }
        try container.dbPool.read { db throws in
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "CMB999NEW").isEmpty)
        }

        // 500 mixed inserts, updates, and deletes + integrity-check.
        var insertedIDs: [UUID] = []
        try container.dbPool.write { db in
            for i in 1...500 {
                let id = UUID()
                insertedIDs.append(id)
                var row = DealRow(
                    id: id,
                    offerKind: i % 2 == 0 ? "campaign" : "reward",
                    domain: "bank",
                    issuerName: "中国银行",
                    title: "中行活动批次_\(i)",
                    benefitSummary: "满200返\(i)元",
                    lifecycleState: i % 2 == 0 ? "in_progress" : "available",
                    hlcTimestamp: String(format: "%010d-0000-mac", 100 + i)
                )
                try row.upsertPreservingRowID(in: db)
            }
            // Update 100 rows and hard-delete 100 rows.
            for id in insertedIDs.prefix(100) {
                try db.execute(
                    sql: "UPDATE deals SET title = title || ' 已更新' WHERE id = ?",
                    arguments: [id.uuidString]
                )
            }
            for id in insertedIDs.suffix(100) {
                try db.execute(sql: "DELETE FROM deals WHERE id = ?", arguments: [id.uuidString])
            }
        }

        let rowIDBeforeVacuum = try container.dbPool.read { db in
            try Int64.fetchOne(db, sql: "SELECT fts_rowid FROM deals WHERE id = ?", arguments: [dealID.uuidString])
        }

        // Run FTS5 integrity-check & VACUUM.
        try container.dbPool.writeWithoutTransaction { db in
            try db.execute(sql: "INSERT INTO deals_fts(deals_fts) VALUES('integrity-check');")
            try db.execute(sql: "VACUUM;")
            try db.execute(sql: "INSERT INTO deals_fts(deals_fts) VALUES('integrity-check');")
        }

        let rowIDAfterVacuum = try container.dbPool.read { db in
            try Int64.fetchOne(db, sql: "SELECT fts_rowid FROM deals WHERE id = ?", arguments: [dealID.uuidString])
        }
        #expect(rowIDBeforeVacuum == rowIDAfterVacuum)

        // Verify FTS search works post-VACUUM and EXPLAIN QUERY PLAN uses FTS index + INTEGER PRIMARY KEY join (zero SCAN deals_fts).
        try container.dbPool.read { db throws in
            #expect(try SchemaMigrations.searchActiveDealIDs(in: db, query: "周三美食立减券") == [dealID.uuidString])
            let planLines = try Row.fetchAll(
                db,
                sql: """
                EXPLAIN QUERY PLAN
                SELECT d.id
                FROM deals_fts
                JOIN deals d ON d.fts_rowid = deals_fts.rowid
                WHERE d.is_deleted = 0 AND deals_fts MATCH '"周三美食立减券"'
                """
            ).compactMap { $0["detail"] as String? }
            let joinedPlan = planLines.joined(separator: " | ")
            #expect(joinedPlan.contains("deals_fts VIRTUAL TABLE INDEX"))
            #expect(joinedPlan.contains(":M"))
            #expect(joinedPlan.contains("SEARCH d USING INTEGER PRIMARY KEY"))
        }
    }

    // MARK: - 3. Clean Pre-Release Legacy Prototype DB Backup & Bootstrap

    @Test("DatabaseContainer archives pre-GRDB prototype SQLite file and opens a clean v1 database")
    func archivesPreGRDBPrototypeDatabase() throws {
        let dir = try makeTempDir(prefix: "p1a-legacy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        // Create an old non-GRDB SQLite file with a legacy `deals` table and no `grdb_migrations`.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        #expect(sqlite3_exec(rawDB, "CREATE TABLE deals (id TEXT PRIMARY KEY, payload BLOB);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        let container = try DatabaseContainer(databaseURL: dbURL)
        let backupURL = try #require(container.archivedLegacyDatabaseURL)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(backupURL.lastPathComponent == "dealradar.pre-grdb.bak.sqlite")

        // New DB has grdb_migrations and normalized tables.
        let hasMigration = try container.dbPool.read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM grdb_migrations WHERE identifier = ?)",
                arguments: [SchemaMigrations.v1MigrationID]
            ) ?? false
        }
        #expect(hasMigration == true)

        // Re-opening the same GRDB database does NOT re-archive it.
        let reopened = try DatabaseContainer(databaseURL: dbURL)
        #expect(reopened.archivedLegacyDatabaseURL == nil)
    }

    // MARK: - 4. AttachmentStore Deduplication, EXIF Stripping & 4-Table Ref-Counted GC

    @Test("AttachmentStore deduplicates images, downscales to <=1600px, strips EXIF/GPS, and safely GCs across all 4 reference tables")
    func attachmentStoreNormalizationAndRefCountedGC() async throws {
        let dir = try makeTempDir(prefix: "p1a-att")
        defer { try? FileManager.default.removeItem(at: dir) }

        let container = try DatabaseContainer(databaseURL: dir.appendingPathComponent("att.sqlite"))
        let store = container.attachments
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // 1. Oversized image (2400x1200) with GPS + EXIF metadata -> downscaled to <=1600px & metadata stripped.
        let oversizedWithGPS = try makePNGData(width: 2400, height: 1200, r: 20, g: 80, b: 160, includeGPSMetadata: true)
        let first = try await store.ingestImageData(oversizedWithGPS, now: t0)
        let duplicate = try await store.ingestImageData(oversizedWithGPS, now: t0.addingTimeInterval(60))
        #expect(first.sha256 == duplicate.sha256)
        #expect(first.sha256.count == 64)
        #expect((first.pixelWidth ?? 0) <= AttachmentStore.maxPixelDimension)
        #expect((first.pixelHeight ?? 0) <= AttachmentStore.maxPixelDimension)
        #expect(FileManager.default.fileExists(atPath: first.fileURL.path))

        // Verify GPS and EXIF user comment were stripped from the stored JPEG.
        let savedBytes = try Data(contentsOf: first.fileURL)
        let source = try #require(CGImageSourceCreateWithData(savedBytes as CFData, nil))
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)

        // 2. Create 6 distinct attachments covering all 4 reference tables + soft-deleted deal_attachment + unreferenced.
        let liveDealAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 10, g: 10, b: 10), now: t0)
        let softDeletedDealTombstoneAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 20, g: 20, b: 20), now: t0)
        let removedFromDealAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 30, g: 30, b: 30), now: t0)
        let actionEntryAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 40, g: 40, b: 40), now: t0)
        let outboxAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 50, g: 50, b: 50), now: t0)
        let scanLogAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 60, g: 60, b: 60), now: t0)
        let unreferencedAtt = try await store.ingestImageData(try makePNGData(width: 100, height: 100, r: 70, g: 70, b: 70), now: t0)

        let liveDealID = UUID()
        let tombstoneDealID = UUID()
        let outboxID = UUID()
        let scanLogID = UUID()

        try await container.dbPool.write { db in
            var liveDeal = DealRow(
                id: liveDealID,
                offerKind: "reward",
                domain: "bank",
                issuerName: "招商银行",
                title: "活跃优惠",
                lifecycleState: "available",
                hlcTimestamp: "0000000001-0000-mac"
            )
            try liveDeal.upsertPreservingRowID(in: db)

            var tombstoneDeal = DealRow(
                id: tombstoneDealID,
                offerKind: "reward",
                domain: "bank",
                issuerName: "浦发银行",
                title: "30天墓碑期优惠",
                lifecycleState: "available",
                hlcTimestamp: "0000000002-0000-mac",
                isDeleted: true,
                deletedAt: t0
            )
            try tombstoneDeal.upsertPreservingRowID(in: db)

            // Live deal_attachment
            try DealAttachmentRow(dealID: liveDealID, attachmentSHA256: liveDealAtt.sha256, hlcTimestamp: "0000000001-0000-mac").insert(db)
            // Soft-deleted deal within 30d tombstone window (deal_attachments.is_deleted = 0)
            try DealAttachmentRow(dealID: tombstoneDealID, attachmentSHA256: softDeletedDealTombstoneAtt.sha256, hlcTimestamp: "0000000002-0000-mac").insert(db)
            // User explicitly removed this image from the deal (deal_attachments.is_deleted = 1) -> MUST be reclaimable without FK error!
            try DealAttachmentRow(dealID: liveDealID, attachmentSHA256: removedFromDealAtt.sha256, isDeleted: true, hlcTimestamp: "0000000003-0000-mac").insert(db)
            // Active action_entry QR attachment
            try ActionEntryRow(dealID: liveDealID, kind: "qrCode", label: "二维码", value: "https://example.com", attachmentSHA256: actionEntryAtt.sha256, hlcTimestamp: "0000000004-0000-mac").insert(db)
            // Queued outbox task attachment
            try OutboxTaskRow(id: outboxID, intent: "import_deal", rawText: "离线截图", state: "queued").insert(db)
            try OutboxTaskAttachmentRow(taskID: outboxID, attachmentSHA256: outboxAtt.sha256).insert(db)
            // Retained failed scan log attachment
            try ScanLogRow(id: scanLogID, sourceKind: "manualImage", outcome: "failed").insert(db)
            try ScanLogAttachmentRow(scanLogID: scanLogID, attachmentSHA256: scanLogAtt.sha256).insert(db)
        }

        // Plant an orphan disk file older than grace window.
        let orphanURL = store.directoryURL.appendingPathComponent("deadbeef-orphan.jpg")
        try Data("orphan".utf8).write(to: orphanURL)
        try FileManager.default.setAttributes(
            [.modificationDate: t0],
            ofItemAtPath: orphanURL.path
        )

        // Running GC within the 24h grace window deletes NOTHING.
        let earlyReport = try await store.runGarbageCollection(now: t0.addingTimeInterval(3600))
        #expect(earlyReport.deletedRowCount == 0)
        #expect(earlyReport.deletedFileCount == 0)
        #expect(earlyReport.deletedOrphanFileCount == 0)

        // Running GC after 25h reclaims: `first`, `removedFromDealAtt`, `unreferencedAtt`, plus `orphanURL`.
        // Preserves: `liveDealAtt`, `softDeletedDealTombstoneAtt`, `actionEntryAtt`, `outboxAtt`, `scanLogAtt`.
        let gcReport = try await store.runGarbageCollection(now: t0.addingTimeInterval(25 * 3600))
        #expect(gcReport.deletedRowCount == 3)
        #expect(gcReport.deletedFileCount == 3)
        #expect(gcReport.deletedOrphanFileCount == 1)

        #expect(FileManager.default.fileExists(atPath: liveDealAtt.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: softDeletedDealTombstoneAtt.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: actionEntryAtt.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: outboxAtt.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: scanLogAtt.fileURL.path))

        #expect(!FileManager.default.fileExists(atPath: first.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: removedFromDealAtt.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: unreferencedAtt.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))

        // Verify ON DELETE RESTRICT protects attachments still referenced by outbox_task_attachments / scan_log_attachments / action_entries.
        await #expect(throws: DatabaseError.self) {
            try await container.dbPool.write { db in
                try db.execute(sql: "DELETE FROM attachments WHERE sha256 = ?", arguments: [outboxAtt.sha256])
            }
        }
        await #expect(throws: DatabaseError.self) {
            try await container.dbPool.write { db in
                try db.execute(sql: "DELETE FROM attachments WHERE sha256 = ?", arguments: [scanLogAtt.sha256])
            }
        }
        await #expect(throws: DatabaseError.self) {
            try await container.dbPool.write { db in
                try db.execute(sql: "DELETE FROM attachments WHERE sha256 = ?", arguments: [actionEntryAtt.sha256])
            }
        }
    }
}
