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

    /// Strips machine-specific paths from a `DealItem` and extracts SHA-256 attachment hashes
    /// so every persisted `DomainEventRecord` is 100% portable across devices.
    internal static func portableSnapshotAndSHAs(from deal: DealItem) -> (portable: DealItem, shas: [String]) {
        func extractSHA(_ path: String) -> String? {
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard stem.count == 64,
                  stem.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
                return nil
            }
            return stem
        }

        var shas: [String] = []
        var seen = Set<String>()
        for path in deal.imageFilePaths {
            if let sha = extractSHA(path), seen.insert(sha).inserted {
                shas.append(sha)
            }
        }
        var portable = deal
        portable.imageFilePaths = []
        portable.actionEntries = deal.actionEntries.map { entry in
            var copy = entry
            if let imgPath = entry.imagePath, let sha = extractSHA(imgPath), seen.insert(sha).inserted {
                shas.append(sha)
            }
            copy.imagePath = nil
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

    /// Dual-writes the appropriate event (`deal.ingested` vs sparse `deal.field_overridden`)
    /// inside the same write transaction as `DealRelationalMapper.writeDealNormalized`.
    internal static func recordDealUpsertDualWrite(
        existing: DealItem?,
        updated: DealItem,
        origin: ChangeOrigin,
        hlc: String,
        now: Date,
        in db: Database
    ) throws {
        let (portableUpdated, shas) = portableSnapshotAndSHAs(from: updated)
        let authority = eventAuthority(for: origin)

        if let existing {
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
                }
            } else {
                try appendDealEvent(
                    dealID: updated.id,
                    hlc: hlc,
                    authority: authority,
                    payload: .ingested(deal: portableUpdated, modelEpoch: 1),
                    attachmentSHAs: shas,
                    createdAt: now,
                    in: db
                )
            }
        } else {
            try appendDealEvent(
                dealID: updated.id,
                hlc: hlc,
                authority: authority,
                payload: .ingested(deal: portableUpdated, modelEpoch: 1),
                attachmentSHAs: shas,
                createdAt: now,
                in: db
            )
        }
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
