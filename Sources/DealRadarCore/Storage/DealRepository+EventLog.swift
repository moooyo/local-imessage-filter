import Foundation
import GRDB

// MARK: - GRDB Rows for Append-Only Event Sourcing (Stage 1)

public struct DomainEventRow: DealRadarGRDBRow {
    public static let databaseTableName = "domain_events"

    public var eventID: String
    public var aggregateType: String
    public var aggregateID: String
    public var hlc: String
    public var authority: String
    public var schemaVersion: Int
    public var eventType: String
    public var payloadJSON: Data
    public var attachmentSHAs: String
    public var createdAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case eventID = "event_id"
        case aggregateType = "aggregate_type"
        case aggregateID = "aggregate_id"
        case hlc
        case authority
        case schemaVersion = "schema_version"
        case eventType = "event_type"
        case payloadJSON = "payload_json"
        case attachmentSHAs = "attachment_shas"
        case createdAt = "created_at"
    }

    public init(from record: DomainEventRecord) {
        let shaJSON = (try? JSONEncoder().encode(record.attachmentSHAs))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        self.eventID = record.id.uuidString
        self.aggregateType = record.aggregateType.rawValue
        self.aggregateID = record.aggregateID.uuidString
        self.hlc = record.hlc
        self.authority = record.authority.rawValue
        self.schemaVersion = record.schemaVersion
        self.eventType = record.eventType
        self.payloadJSON = record.payloadJSON
        self.attachmentSHAs = shaJSON
        self.createdAt = record.createdAt
    }

    public func toDomainRecord() -> DomainEventRecord? {
        guard let id = UUID(uuidString: eventID),
              let aggType = DomainAggregateType(rawValue: aggregateType),
              let aggID = UUID(uuidString: aggregateID),
              let auth = DomainEventAuthority(rawValue: authority) else {
            return nil
        }
        let shas = (try? JSONDecoder().decode([String].self, from: Data(attachmentSHAs.utf8))) ?? []
        return DomainEventRecord(
            id: id,
            aggregateType: aggType,
            aggregateID: aggID,
            hlc: hlc,
            authority: auth,
            schemaVersion: schemaVersion,
            eventType: eventType,
            payloadJSON: payloadJSON,
            attachmentSHAs: shas,
            createdAt: createdAt
        )
    }
}

public struct DomainEventSnapshotRow: DealRadarGRDBRow {
    public static let databaseTableName = "domain_event_snapshots"

    public var aggregateType: String
    public var aggregateID: String
    public var snapshotHLC: String
    public var lockedFieldsJSON: String
    public var payloadJSON: Data
    public var compactedAt: Date

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case aggregateType = "aggregate_type"
        case aggregateID = "aggregate_id"
        case snapshotHLC = "snapshot_hlc"
        case lockedFieldsJSON = "locked_fields_json"
        case payloadJSON = "payload_json"
        case compactedAt = "compacted_at"
    }
}

// MARK: - DealRepository Event Sourcing Stage-1 Dual-Write & Verification

extension DealRepository {
    internal static func eventAuthority(
        for origin: ChangeOrigin,
        progressOrigin: ProgressEventOrigin? = nil
    ) -> DomainEventAuthority {
        if let progressOrigin, progressOrigin == .autoTransactionDelta {
            return .autoTransaction
        }
        switch origin {
        case .localUser: return .userAuthoritative
        case .localIngestion: return .aiInference
        case .localTransaction: return .autoTransaction
        case .remoteSync, .maintenance, .rollover: return .systemMaintenance
        }
    }

    internal static func extractCanonicalSHA256(from pathOrKey: String) -> String? {
        let stem = URL(fileURLWithPath: pathOrKey).deletingPathExtension().lastPathComponent
        guard stem.count == 64,
              stem.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return nil
        }
        return stem
    }

    /// Strips machine-specific directory paths from a `DealItem`, replacing canonical `AttachmentStore`
    /// paths with portable `"<sha256>.jpg"` keys and returning deduplicated SHA-256 attachment hashes
    /// so every persisted `DomainEventRecord` is 100% portable across devices.
    internal static func portableSnapshotAndSHAs(from deal: DealItem) -> (portable: DealItem, shas: [String]) {
        var shas: [String] = []
        var seen = Set<String>()
        var portableImageKeys: [String] = []
        for path in deal.imageFilePaths {
            if let sha = extractCanonicalSHA256(from: path) {
                if seen.insert(sha).inserted {
                    shas.append(sha)
                }
                portableImageKeys.append("\(sha).jpg")
            }
        }
        var portable = deal
        portable.imageFilePaths = portableImageKeys
        portable.actionEntries = deal.actionEntries.map { entry in
            var copy = entry
            if let imgPath = entry.imagePath, let sha = extractCanonicalSHA256(from: imgPath) {
                if seen.insert(sha).inserted {
                    shas.append(sha)
                }
                copy.imagePath = "\(sha).jpg"
            } else {
                copy.imagePath = nil
            }
            return copy
        }
        return (portable, shas)
    }

    internal static func appendDomainEvent(_ record: DomainEventRecord, in db: Database) throws {
        let row = DomainEventRow(from: record)
        try row.insert(db, onConflict: .ignore)
    }

    internal static func appendDealEvent(
        dealID: UUID,
        hlc: String,
        authority: DomainEventAuthority,
        payload: DealEventPayload,
        attachmentSHAs: [String] = [],
        createdAt: Date = Date(),
        in db: Database
    ) throws {
        let record = try DomainEventRecord.makeDealEvent(
            dealID: dealID,
            hlc: hlc,
            authority: authority,
            payload: payload,
            attachmentSHAs: attachmentSHAs,
            createdAt: createdAt
        )
        try appendDomainEvent(record, in: db)
    }

    /// Ensures pre-v13 deals already in SQLite have a genesis `deal.ingested` event in `domain_events`
    /// before appending any incremental delta event (seamless zero-downtime upgrade path).
    internal static func ensureDealGenesisEventIfMissing(
        existing: DealItem,
        in db: Database
    ) throws {
        let count = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM domain_events WHERE aggregate_type = 'deal' AND aggregate_id = ?",
            arguments: [existing.id.uuidString]
        ) ?? 0
        guard count == 0 else { return }
        let (portable, shas) = portableSnapshotAndSHAs(from: existing)
        let genesisHLC = (existing.hlcTimestamp?.isEmpty == false)
            ? existing.hlcTimestamp!
            : "000000000000000000-0000-GENESIS"
        try appendDealEvent(
            dealID: existing.id,
            hlc: genesisHLC,
            authority: existing.userEdited ? .userAuthoritative : .aiInference,
            payload: .ingested(deal: portable, modelEpoch: 1),
            attachmentSHAs: shas,
            createdAt: existing.discoveredAt,
            in: db
        )
    }

    /// Snapshot-accelerated reduction inside an active SQLite transaction: loads any persisted
    /// `domain_event_snapshots` checkpoint first, then folds ONLY tail events with `hlc > snapshot_hlc`.
    internal static func reduceDealInTransaction(
        id dealID: UUID,
        in db: Database
    ) throws -> (state: DealEventReducer.ReducedDealState, tailEventCount: Int, latestSHAs: [String])? {
        let snapshotRow = try DomainEventSnapshotRow.fetchOne(
            db,
            sql: """
            SELECT * FROM domain_event_snapshots
            WHERE aggregate_type = 'deal' AND aggregate_id = ?
            """,
            arguments: [dealID.uuidString]
        )

        var seedEvents: [DomainEventRecord] = []
        let tailRows: [DomainEventRow]
        if let snap = snapshotRow {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let snapDeal = try? decoder.decode(DealItem.self, from: snap.payloadJSON) {
                let lockedArr = (try? decoder.decode([String].self, from: Data(snap.lockedFieldsJSON.utf8))) ?? []
                let snapRecord = try DomainEventRecord.makeDealEvent(
                    dealID: dealID,
                    hlc: snap.snapshotHLC,
                    authority: .systemMaintenance,
                    payload: .snapshotCompacted(
                        deal: snapDeal,
                        lockedUserFields: Set(lockedArr),
                        compactedThroughHLC: snap.snapshotHLC
                    ),
                    createdAt: snap.compactedAt
                )
                seedEvents.append(snapRecord)
            }
            tailRows = try DomainEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM domain_events
                WHERE aggregate_type = 'deal' AND aggregate_id = ? AND hlc > ?
                ORDER BY hlc ASC, event_id ASC
                """,
                arguments: [dealID.uuidString, snap.snapshotHLC]
            )
        } else {
            tailRows = try DomainEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM domain_events
                WHERE aggregate_type = 'deal' AND aggregate_id = ?
                ORDER BY hlc ASC, event_id ASC
                """,
                arguments: [dealID.uuidString]
            )
        }

        let tailRecords = tailRows.compactMap { $0.toDomainRecord() }
        let combined = seedEvents + tailRecords
        guard let reduced = DealEventReducer.reduce(combined) else { return nil }

        var collectedSHAs: [String] = []
        var seenSHAs = Set<String>()
        for rec in tailRecords {
            for sha in rec.attachmentSHAs where seenSHAs.insert(sha).inserted {
                collectedSHAs.append(sha)
            }
        }
        return (reduced, tailRecords.count, collectedSHAs)
    }

    /// Stage-2 Single-Source-of-Truth Materializer: folds `domain_event_snapshots` + `domain_events`
    /// via `DealEventReducer`, restores local attachment paths from `AttachmentStore` (preserving
    /// caller-supplied local paths when present), and writes the materialized projection into SQLite.
    @discardableResult
    internal static func materializeDealFromEventsInTransaction(
        dealID: UUID,
        preserveLocalPathsFrom pathSource: DealItem? = nil,
        preserveExistingLedger: Bool = true,
        markSyncDirty: Bool = true,
        autoCompactThreshold: Int = 50,
        in db: Database,
        attachments: AttachmentStore
    ) throws -> DealItem? {
        guard let folded = try reduceDealInTransaction(id: dealID, in: db) else {
            return nil
        }
        var materialized = folded.state.deal

        // Resolve portable canonical `"<sha256>.jpg"` keys to local AttachmentStore paths,
        // and preserve any non-canonical caller-supplied local paths when present.
        func resolvePortablePath(_ raw: String) -> String? {
            if let sha = extractCanonicalSHA256(from: raw) {
                let url = attachments.fileURL(for: sha)
                return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
            }
            return FileManager.default.fileExists(atPath: raw) ? raw : nil
        }

        materialized.imageFilePaths = materialized.imageFilePaths.compactMap(resolvePortablePath)
        materialized.actionEntries = materialized.actionEntries.map { entry in
            var copy = entry
            if let rawPath = copy.imagePath {
                copy.imagePath = resolvePortablePath(rawPath)
            }
            return copy
        }

        if let pathSource {
            if materialized.imageFilePaths.isEmpty && !pathSource.imageFilePaths.isEmpty {
                materialized.imageFilePaths = pathSource.imageFilePaths
            }
            let pathByEntryID = Dictionary(
                pathSource.actionEntries.compactMap { entry -> (UUID, String)? in
                    guard let p = entry.imagePath, !p.isEmpty else { return nil }
                    return (entry.id, p)
                },
                uniquingKeysWith: { first, _ in first }
            )
            if !pathByEntryID.isEmpty {
                materialized.actionEntries = materialized.actionEntries.map { entry in
                    var copy = entry
                    if copy.imagePath == nil, let local = pathByEntryID[entry.id] {
                        copy.imagePath = local
                    }
                    return copy
                }
            }
        }

        try DealRelationalMapper.writeDealNormalized(
            materialized,
            preserveExistingLedger: preserveExistingLedger,
            hlc: folded.state.lastAppliedHLC,
            markSyncDirty: markSyncDirty,
            in: db
        )

        // Automatic non-destructive snapshot checkpoint when tail exceeds threshold.
        if folded.tailEventCount >= autoCompactThreshold {
            let allRows = try DomainEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM domain_events
                WHERE aggregate_type = 'deal' AND aggregate_id = ?
                ORDER BY hlc ASC, event_id ASC
                """,
                arguments: [dealID.uuidString]
            )
            let allRecords = allRows.compactMap { $0.toDomainRecord() }
            if let compacted = try? DealEventReducer.compact(events: allRecords, retainTailCount: 20),
               case .snapshotCompacted(let snapDeal, let lockedFields, let throughHLC) = try? compacted.snapshot.decodeDealPayload() {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                if let dealData = try? encoder.encode(snapDeal),
                   let lockedData = try? encoder.encode(Array(lockedFields).sorted()) {
                    let row = DomainEventSnapshotRow(
                        aggregateType: DomainAggregateType.deal.rawValue,
                        aggregateID: dealID.uuidString,
                        snapshotHLC: throughHLC,
                        lockedFieldsJSON: String(data: lockedData, encoding: .utf8) ?? "[]",
                        payloadJSON: dealData,
                        compactedAt: Date()
                    )
                    try row.save(db)
                }
            }
        }

        return try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? materialized
    }

    /// Dual-writes the appropriate event (`deal.ingested` vs sparse `deal.field_overridden`)
    /// inside the same write transaction as `DealRelationalMapper.writeDealNormalized`.
    internal static func recordDealUpsertDualWrite(
        existing: DealItem?,
        updated: DealItem,
        origin: ChangeOrigin,
        hlc: String,
        now: Date,
        modelEpoch: Int = 1,
        in db: Database
    ) throws -> Bool {
        let (portableUpdated, shas) = portableSnapshotAndSHAs(from: updated)
        let authority = eventAuthority(for: origin)

        if let existing {
            try ensureDealGenesisEventIfMissing(existing: existing, in: db)
            let (portableExisting, _) = portableSnapshotAndSHAs(from: existing)
            if authority == .userAuthoritative {
                if let patch = DealEventReducer.diffFieldPatch(before: portableExisting, after: portableUpdated) {
                    try appendDealEvent(
                        dealID: updated.id,
                        hlc: hlc,
                        authority: .userAuthoritative,
                        payload: .fieldOverridden(patch: patch),
                        attachmentSHAs: shas,
                        createdAt: now,
                        in: db
                    )
                    return true
                }
                return false
            } else {
                try appendDealEvent(
                    dealID: updated.id,
                    hlc: hlc,
                    authority: authority,
                    payload: .ingested(deal: portableUpdated, modelEpoch: modelEpoch),
                    attachmentSHAs: shas,
                    createdAt: now,
                    in: db
                )
                return true
            }
        } else {
            try appendDealEvent(
                dealID: updated.id,
                hlc: hlc,
                authority: authority,
                payload: .ingested(deal: portableUpdated, modelEpoch: modelEpoch),
                attachmentSHAs: shas,
                createdAt: now,
                in: db
            )
            return true
        }
    }

    // MARK: - Stage-2 Public Model Replay, Projection Rebuild & Remote Event Materialization

    /// Re-ingests an existing deal with a newer AI model (`modelEpoch >= 2`) via the event log:
    /// upgrades all unlocked AI fields while preserving every field previously edited or transitioned by the user.
    @discardableResult
    public func reingestDealWithNewerModel(
        _ reextractedDeal: DealItem,
        modelEpoch: Int = 2,
        preserveExistingLedger: Bool = true
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            let existing = try DealRelationalMapper.hydrateDeal(id: reextractedDeal.id, in: db, attachments: attachments)
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            if let existing {
                try Self.ensureDealGenesisEventIfMissing(existing: existing, in: db)
            }
            var reextracted = reextractedDeal
            if reextracted.ruleSpec == nil {
                reextracted.ruleSpec = OfferConditionCompiler.compile(from: reextracted, receivedAt: reextracted.discoveredAt)
            }
            let (portable, shas) = Self.portableSnapshotAndSHAs(from: reextracted)
            try Self.appendDealEvent(
                dealID: reextractedDeal.id,
                hlc: hlc.encodedString,
                authority: .aiInference,
                payload: .ingested(deal: portable, modelEpoch: max(2, modelEpoch)),
                attachmentSHAs: shas,
                createdAt: now,
                in: db
            )
            let materialized = try Self.materializeDealFromEventsInTransaction(
                dealID: reextractedDeal.id,
                preserveLocalPathsFrom: existing ?? reextractedDeal,
                preserveExistingLedger: preserveExistingLedger,
                markSyncDirty: true,
                in: db,
                attachments: attachments
            ) ?? reextractedDeal
            return (materialized, hlc)
        }
        broadcast(.dealsUpserted(ids: [result.0.id], origin: .localIngestion))
        return result
    }

    /// Rebuilds a single deal's entire normalized SQLite projection (`deals`, child tables, `deals_fts`)
    /// purely from `domain_event_snapshots` + `domain_events`.
    @discardableResult
    public func rebuildDealProjectionFromEventLog(dealID: UUID) async throws -> DealItem? {
        let attachments = self.attachments
        let rebuilt: DealItem? = try await dbPool.write { db in
            let existing = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments)
            return try Self.materializeDealFromEventsInTransaction(
                dealID: dealID,
                preserveLocalPathsFrom: existing,
                preserveExistingLedger: false,
                markSyncDirty: false,
                in: db,
                attachments: attachments
            )
        }
        if let rebuilt {
            broadcast(.dealsUpserted(ids: [rebuilt.id], origin: .maintenance))
        }
        return rebuilt
    }

    /// Rebuilds every deal aggregate present in `domain_events` into the SQLite materialized views.
    @discardableResult
    public func rebuildAllDealProjectionsFromEventLog() async throws -> Int {
        let attachments = self.attachments
        let rebuiltIDs: [UUID] = try await dbPool.write { db in
            let rawIDs = try String.fetchAll(
                db,
                sql: "SELECT DISTINCT aggregate_id FROM domain_events WHERE aggregate_type = 'deal'"
            )
            var out: [UUID] = []
            for raw in rawIDs {
                guard let id = UUID(uuidString: raw) else { continue }
                let existing = try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments)
                if try Self.materializeDealFromEventsInTransaction(
                    dealID: id,
                    preserveLocalPathsFrom: existing,
                    preserveExistingLedger: false,
                    markSyncDirty: false,
                    in: db,
                    attachments: attachments
                ) != nil {
                    out.append(id)
                }
            }
            return out
        }
        if !rebuiltIDs.isEmpty {
            broadcast(.dealsUpserted(ids: rebuiltIDs, origin: .maintenance))
        }
        return rebuiltIDs.count
    }

    /// Deterministically recompiles structured `OfferRuleSpec` ASTs for all active deals via
    /// `reingestDealWithNewerModel` (`modelEpoch`), upgrading unlocked rule specs without clobbering
    /// user-edited fields or `enrollmentCompleted` checkmarks.
    @discardableResult
    public func recompileAllRuleSpecsFromEventLog(modelEpoch: Int = 2) async throws -> Int {
        let deals = try await loadAllDeals(includeDeleted: false)
        var updatedCount = 0
        for var deal in deals {
            let compiled = OfferConditionCompiler.compile(from: deal, receivedAt: deal.discoveredAt)
            if deal.ruleSpec != compiled {
                deal.ruleSpec = compiled
                _ = try await reingestDealWithNewerModel(deal, modelEpoch: modelEpoch)
                updatedCount += 1
            }
        }
        return updatedCount
    }

    /// Idempotently ingests remote `DomainEventRecord`s (possibly out-of-order or duplicated),
    /// advances the local HLC to preserve causality, optionally marks those event IDs synced on
    /// `markSyncedChannel`, and re-materializes every affected `deal` aggregate inside a single
    /// atomic SQLite transaction.
    @discardableResult
    public func appendAndMaterializeRemoteDomainEvents(
        _ events: [DomainEventRecord],
        markSyncedChannel: String? = nil
    ) async throws -> [DealItem] {
        guard !events.isEmpty else { return [] }
        let nodeID = self.nodeID
        let attachments = self.attachments
        let materialized: [DealItem] = try await dbPool.write { db in
            var affectedDealIDs: [UUID] = []
            var seen = Set<UUID>()
            for ev in events {
                if let remoteHLC = HybridLogicalClock.parse(ev.hlc) {
                    _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC)
                }
                try Self.appendDomainEvent(ev, in: db)
                if ev.aggregateType == .deal && seen.insert(ev.aggregateID).inserted {
                    affectedDealIDs.append(ev.aggregateID)
                }
            }
            var out: [DealItem] = []
            for id in affectedDealIDs {
                let existing = try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments)
                if let rebuilt = try Self.materializeDealFromEventsInTransaction(
                    dealID: id,
                    preserveLocalPathsFrom: existing,
                    preserveExistingLedger: false,
                    markSyncDirty: false,
                    in: db,
                    attachments: attachments
                ) {
                    try db.execute(
                        sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                        arguments: [id.uuidString]
                    )
                    out.append(rebuilt)
                }
            }
            return out
        }
        if let channel = markSyncedChannel {
            try await markDomainEventsSynced(ids: events.map(\.id), channel: channel)
        }
        let activeIDs = materialized.filter { !$0.isDeleted }.map(\.id)
        let deletedIDs = materialized.filter { $0.isDeleted }.map(\.id)
        if !activeIDs.isEmpty {
            broadcast(.dealsUpserted(ids: activeIDs, origin: .remoteSync))
        }
        if !deletedIDs.isEmpty {
            broadcast(.dealsSoftDeleted(ids: deletedIDs, origin: .remoteSync))
        }
        return materialized
    }

    // MARK: - Stage-3 Event-Stream Sync Queries & Channel Watermarks

    private static func syncedEventsKVKey(for channel: String) -> String {
        "domain_events_synced_ids.\(channel)"
    }

    /// Returns a lightweight `[eventID: hlc]` map for all locally stored deal domain events
    /// (ensuring any pre-existing deal rows without a genesis event are backfilled first).
    public func loadAllDealDomainEventIDsAndHLCs() async throws -> [UUID: String] {
        let attachments = self.attachments
        return try await dbPool.write { db in
            // Backfill genesis events for any legacy/pre-v13 deals that do not yet have a domain event.
            let missingIDs = try String.fetchAll(
                db,
                sql: """
                SELECT d.id FROM deals d
                WHERE NOT EXISTS (
                    SELECT 1 FROM domain_events e
                    WHERE e.aggregate_type = 'deal' AND e.aggregate_id = d.id
                )
                """
            )
            for rawID in missingIDs {
                if let dealID = UUID(uuidString: rawID),
                   let deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) {
                    try Self.ensureDealGenesisEventIfMissing(existing: deal, in: db)
                }
            }

            let rows = try Row.fetchAll(
                db,
                sql: "SELECT event_id, hlc FROM domain_events WHERE aggregate_type = 'deal'"
            )
            var out: [UUID: String] = [:]
            out.reserveCapacity(rows.count)
            for row in rows {
                if let rawID: String = row["event_id"],
                   let id = UUID(uuidString: rawID),
                   let hlc: String = row["hlc"] {
                    out[id] = hlc
                }
            }
            return out
        }
    }

    /// Loads a single `DomainEventRecord` by its immutable event ID.
    public func loadDomainEvent(id: UUID) async throws -> DomainEventRecord? {
        try await dbPool.read { db in
            try DomainEventRow
                .filter(DomainEventRow.CodingKeys.eventID == id.uuidString)
                .fetchOne(db)?
                .toDomainRecord()
        }
    }

    /// Loads a specific batch of `DomainEventRecord`s by ID, ordered strictly by `(hlc, event_id)`.
    public func loadDomainEvents(ids: [UUID]) async throws -> [DomainEventRecord] {
        guard !ids.isEmpty else { return [] }
        let idStrings = ids.map(\.uuidString)
        return try await dbPool.read { db in
            let rows = try DomainEventRow
                .filter(idStrings.contains(DomainEventRow.CodingKeys.eventID))
                .order(DomainEventRow.CodingKeys.hlc.asc, DomainEventRow.CodingKeys.eventID.asc)
                .fetchAll(db)
            return rows.compactMap { $0.toDomainRecord() }
        }
    }

    /// Returns all deal `DomainEventRecord` IDs that have not yet been acknowledged as uploaded on `channel`.
    public func loadUnsyncedDealDomainEventIDs(channel: String) async throws -> [UUID] {
        let allMap = try await loadAllDealDomainEventIDsAndHLCs()
        let syncedSet = await loadSyncedDomainEventIDSet(channel: channel)
        let unsynced = allMap.filter { !syncedSet.contains($0.key.uuidString) }
        return unsynced
            .sorted { lhs, rhs in
                let cmp = HybridLogicalClock.compare(lhs.value, rhs.value)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.key.uuidString < rhs.key.uuidString
            }
            .map(\.key)
    }

    /// Records the given `DomainEventRecord` IDs as durably uploaded on `channel` (e.g. `"cloudkit"`).
    public func markDomainEventsSynced(ids: [UUID], channel: String) async throws {
        guard !ids.isEmpty else { return }
        var synced = await loadSyncedDomainEventIDSet(channel: channel)
        for id in ids {
            synced.insert(id.uuidString)
        }
        let encoded = try JSONEncoder().encode(Array(synced).sorted())
        try await saveKV(key: Self.syncedEventsKVKey(for: channel), value: encoded)
    }

    private func loadSyncedDomainEventIDSet(channel: String) async -> Set<String> {
        guard let data = await loadKV(key: Self.syncedEventsKVKey(for: channel)),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(arr)
    }

    // MARK: - Public Event Log Queries, Compaction & Parity Verification

    /// Loads all immutable events for a single aggregate ordered strictly by `(hlc, event_id)`.
    public func loadDomainEvents(
        aggregateType: DomainAggregateType,
        aggregateID: UUID,
        afterHLC: String? = nil
    ) async throws -> [DomainEventRecord] {
        try await dbPool.read { db in
            let rows: [DomainEventRow]
            if let afterHLC, !afterHLC.isEmpty {
                rows = try DomainEventRow.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM domain_events
                    WHERE aggregate_type = ? AND aggregate_id = ? AND hlc > ?
                    ORDER BY hlc ASC, event_id ASC
                    """,
                    arguments: [aggregateType.rawValue, aggregateID.uuidString, afterHLC]
                )
            } else {
                rows = try DomainEventRow.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM domain_events
                    WHERE aggregate_type = ? AND aggregate_id = ?
                    ORDER BY hlc ASC, event_id ASC
                    """,
                    arguments: [aggregateType.rawValue, aggregateID.uuidString]
                )
            }
            return rows.compactMap { $0.toDomainRecord() }
        }
    }

    /// Loads global domain events strictly after `afterHLC` for incremental event-stream synchronization.
    public func loadDomainEvents(
        afterHLC: String? = nil,
        limit: Int = 500
    ) async throws -> [DomainEventRecord] {
        let clampedLimit = max(1, min(limit, 5000))
        return try await dbPool.read { db in
            let rows: [DomainEventRow]
            if let afterHLC, !afterHLC.isEmpty {
                rows = try DomainEventRow.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM domain_events
                    WHERE hlc > ?
                    ORDER BY hlc ASC, event_id ASC
                    LIMIT ?
                    """,
                    arguments: [afterHLC, clampedLimit]
                )
            } else {
                rows = try DomainEventRow.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM domain_events
                    ORDER BY hlc ASC, event_id ASC
                    LIMIT ?
                    """,
                    arguments: [clampedLimit]
                )
            }
            return rows.compactMap { $0.toDomainRecord() }
        }
    }

    /// Materializes a compacted snapshot checkpoint in `domain_event_snapshots` for a deal without
    /// deleting raw audit history from `domain_events`.
    @discardableResult
    public func compactDealEventSnapshot(
        dealID: UUID,
        retainTailCount: Int = 20
    ) async throws -> DomainEventSnapshotRow? {
        let events = try await loadDomainEvents(aggregateType: .deal, aggregateID: dealID)
        guard let compacted = try DealEventReducer.compact(events: events, retainTailCount: retainTailCount) else {
            return nil
        }
        guard case .snapshotCompacted(let snapDeal, let lockedFields, let throughHLC) = try compacted.snapshot.decodeDealPayload() else {
            return nil
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let dealData = try encoder.encode(snapDeal)
        let lockedJSON = String(data: try encoder.encode(Array(lockedFields).sorted()), encoding: .utf8) ?? "[]"
        let row = DomainEventSnapshotRow(
            aggregateType: DomainAggregateType.deal.rawValue,
            aggregateID: dealID.uuidString,
            snapshotHLC: throughHLC,
            lockedFieldsJSON: lockedJSON,
            payloadJSON: dealData,
            compactedAt: Date()
        )
        try await dbPool.write { db in
            try row.save(db)
        }
        return row
    }

    /// Stage-1 dual-write verification: folds `domain_events` for `dealID` via `DealEventReducer`
    /// and verifies field-level parity against the materialized SQLite `deals` row.
    public func verifyDealEventProjection(dealID: UUID) async throws -> DealProjectionParityReport {
        let events = try await loadDomainEvents(aggregateType: .deal, aggregateID: dealID)
        guard let reduced = DealEventReducer.reduce(events) else {
            return DealProjectionParityReport(dealID: dealID, eventCount: 0, mismatches: ["no_domain_events"])
        }
        guard let live = await loadDeal(id: dealID) else {
            if reduced.deal.isDeleted {
                return DealProjectionParityReport(dealID: dealID, eventCount: events.count, mismatches: [])
            }
            return DealProjectionParityReport(dealID: dealID, eventCount: events.count, mismatches: ["live_deal_missing"])
        }

        let r = reduced.deal
        var mismatches: [String] = []
        if r.offerKind != live.offerKind { mismatches.append("offerKind:\(r.offerKind)!=\(live.offerKind)") }
        if r.issuerName != live.issuerName { mismatches.append("issuerName:\(r.issuerName)!=\(live.issuerName)") }
        if r.domain != live.domain { mismatches.append("domain:\(r.domain)!=\(live.domain)") }
        if r.title != live.title { mismatches.append("title:\(r.title)!=\(live.title)") }
        if r.benefitSummary != live.benefitSummary { mismatches.append("benefitSummary") }
        if r.regionScope != live.regionScope { mismatches.append("regionScope:\(r.regionScope)!=\(live.regionScope)") }
        if r.lifecycle != live.lifecycle { mismatches.append("lifecycle:\(r.lifecycle)!=\(live.lifecycle)") }
        if r.restoreEpoch != live.restoreEpoch { mismatches.append("restoreEpoch:\(r.restoreEpoch)!=\(live.restoreEpoch)") }
        if r.isRead != live.isRead { mismatches.append("isRead:\(r.isRead)!=\(live.isRead)") }
        if r.isDeleted != live.isDeleted { mismatches.append("isDeleted:\(r.isDeleted)!=\(live.isDeleted)") }
        if r.enrollmentCompleted != live.enrollmentCompleted {
            mismatches.append("enrollmentCompleted:\(r.enrollmentCompleted)!=\(live.enrollmentCompleted)")
        }
        if r.conditions != live.conditions { mismatches.append("conditions") }
        if let rc = r.campaign, let lc = live.campaign {
            if abs(rc.currentValue - lc.currentValue) > 0.01 {
                mismatches.append("campaign.currentValue:\(rc.currentValue)!=\(lc.currentValue)")
            }
            if abs(rc.targetValue - lc.targetValue) > 0.01 {
                mismatches.append("campaign.targetValue:\(rc.targetValue)!=\(lc.targetValue)")
            }
            if rc.progressUnit != lc.progressUnit {
                mismatches.append("campaign.progressUnit:\(rc.progressUnit)!=\(lc.progressUnit)")
            }
        } else if (r.campaign == nil) != (live.campaign == nil) {
            mismatches.append("campaign_presence")
        }

        return DealProjectionParityReport(
            dealID: dealID,
            eventCount: events.count,
            mismatches: mismatches
        )
    }
}
