import Foundation
import GRDB

extension DealRepository {

    // MARK: - Reactive Observation & Reads

    public nonisolated func observeMileageAccounts() -> AsyncThrowingStream<[MileageAccount], Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchMileageAccounts(in: db)
        }
        return makeStream(from: observation)
    }

    public func loadMileageAccounts() async throws -> [MileageAccount] {
        try await dbPool.read { db in
            try Self.fetchMileageAccounts(in: db)
        }
    }

    public func loadMileageAccount(id: UUID) async -> MileageAccount? {
        try? await dbPool.read { db in
            try Self.hydrateMileageAccount(id: id, in: db)
        }
    }

    public func loadMileageAccount(issuerName: String) async -> MileageAccount? {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return try? await dbPool.read { db in
            guard let row = try MileageAccountRow
                .filter(MileageAccountRow.CodingKeys.isDeleted == false && MileageAccountRow.CodingKeys.issuerName == canonical)
                .fetchOne(db) else {
                return nil
            }
            return try Self.hydrateMileageAccount(row: row, in: db)
        }
    }

    // MARK: - Writes & Seeding

    /// Idempotently creates accounts for any preset airlines not yet tracked by the user.
    @discardableResult
    public func seedPresetMileageAccounts(_ presets: [AirlineMileageProgramPreset]) async throws -> [MileageAccount] {
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            let now = Date()
            var created: [MileageAccount] = []
            for preset in presets {
                let exists = try MileageAccountRow
                    .filter(MileageAccountRow.CodingKeys.isDeleted == false && MileageAccountRow.CodingKeys.issuerName == preset.issuerName)
                    .fetchCount(db) > 0
                if exists { continue }
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                let account = MileageAccount(
                    issuerName: preset.issuerName,
                    programName: preset.programName,
                    unitLabel: preset.unitLabel,
                    expiryPolicy: preset.expiryPolicy,
                    expiryMonths: preset.expiryMonths,
                    createdAt: now,
                    updatedAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                try MileageAccountRow(from: account).save(db)
                created.append(account)
            }
            return created
        }
    }

    @discardableResult
    public func upsertMileageAccount(_ account: MileageAccount) async throws -> MileageAccount {
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            var copy = account
            copy.updatedAt = now
            copy.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: copy).save(db)
            return try Self.hydrateMileageAccount(id: copy.id, in: db) ?? copy
        }
    }

    public func softDeleteMileageAccount(id: UUID) async throws {
        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE mileage_accounts SET is_deleted = 1, updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, id.uuidString]
            )
        }
    }

    public func updateMileageSessionStatus(accountID: UUID, status: MileageSessionStatus) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE mileage_accounts SET session_status = ?, updated_at = ? WHERE id = ?",
                arguments: [status.rawValue, Date().timeIntervalSince1970, accountID.uuidString]
            )
        }
    }

    /// Applies an authoritative mileage checkpoint (from WebView scrape, App screenshot AI, SMS balance, or manual calibration)
    /// and optionally updates metadata (`tierName`, `memberNumberMasked`) and expiry batches atomically.
    @discardableResult
    public func appendMileageCheckpoint(
        accountID: UUID,
        balance: Double,
        asOf: Date = Date(),
        source: MileageSyncSource,
        tierName: String? = nil,
        memberNumberMasked: String? = nil,
        expiringBatches: [ParsedMileageExpiryBatch] = [],
        replaceBatchesFromSameSource: Bool = false,
        note: String = "",
        sourceLabel: String = ""
    ) async throws -> MileageAccount {
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            guard var account = try Self.hydrateMileageAccount(id: accountID, in: db) else {
                throw DealRepositoryError.dealNotFound(accountID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let event = MileageEvent(
                accountID: accountID,
                kind: .checkpoint,
                effectiveAt: asOf,
                asOf: asOf,
                authoritativeValue: max(0, balance),
                source: source,
                sourceLabel: sourceLabel.isEmpty ? source.displayName : sourceLabel,
                note: note,
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            try MileageEventRow(from: event).insert(db)
            account.events.insert(event, at: 0)
            account.recomputeDerivedBalance()
            account.lastSyncSource = source
            if source == .webview {
                account.sessionStatus = .active
            }
            if let tierName, !tierName.isEmpty {
                account.tierName = tierName
            }
            if let memberNumberMasked, !memberNumberMasked.isEmpty {
                account.memberNumberMasked = memberNumberMasked
            }
            if account.lastActivityAt == nil || asOf > (account.lastActivityAt ?? .distantPast) {
                if balance != account.verifiedBalance || account.lastActivityAt == nil {
                    account.lastActivityAt = asOf
                }
            }
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)

            if !expiringBatches.isEmpty {
                if replaceBatchesFromSameSource {
                    try db.execute(
                        sql: "DELETE FROM mileage_expiry_batches WHERE account_id = ? AND source = ? AND is_resolved = 0",
                        arguments: [accountID.uuidString, source.rawValue]
                    )
                }
                for parsed in expiringBatches where parsed.milesAmount > 0 {
                    try Self.upsertParsedExpiryBatch(
                        parsed,
                        accountID: accountID,
                        source: source,
                        now: now,
                        in: db
                    )
                }
            }

            return try Self.hydrateMileageAccount(id: accountID, in: db) ?? account
        }
    }

    /// Appends a signed mileage delta (e.g., flight credit SMS, redemption deduction, manual earn/burn).
    /// Idempotent when `sourceMessageID` is provided so re-scanning Messages never double-counts.
    @discardableResult
    public func appendMileageDelta(
        accountID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        source: MileageSyncSource,
        sourceMessageID: String? = nil,
        note: String = "",
        sourceLabel: String = ""
    ) async throws -> (account: MileageAccount, inserted: Bool) {
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            guard var account = try Self.hydrateMileageAccount(id: accountID, in: db) else {
                throw DealRepositoryError.dealNotFound(accountID)
            }
            if let msgID = sourceMessageID, !msgID.isEmpty {
                let already = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM mileage_events WHERE account_id = ? AND source_message_id = ?",
                    arguments: [accountID.uuidString, msgID]
                ) ?? 0
                if already > 0 {
                    return (account, false)
                }
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let event = MileageEvent(
                accountID: accountID,
                kind: .delta,
                effectiveAt: effectiveAt,
                signedDelta: signedDelta,
                source: source,
                sourceMessageID: sourceMessageID,
                sourceLabel: sourceLabel.isEmpty ? source.displayName : sourceLabel,
                note: note,
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            try MileageEventRow(from: event).insert(db)
            account.events.insert(event, at: 0)
            account.recomputeDerivedBalance()
            if account.lastActivityAt == nil || effectiveAt > (account.lastActivityAt ?? .distantPast) {
                account.lastActivityAt = effectiveAt
            }
            account.lastSyncSource = source
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)
            let hydrated = try Self.hydrateMileageAccount(id: accountID, in: db) ?? account
            return (hydrated, true)
        }
    }

    /// Ingests a parsed airline SMS snapshot into the matching account (creating the preset account automatically
    /// if it's a recognized airline), idempotently by `sourceMessageID`.
    @discardableResult
    public func ingestAirlineMileageSMS(
        snapshot: ParsedMileageSnapshot,
        sourceMessageID: String,
        receivedAt: Date,
        snippet: String
    ) async throws -> (account: MileageAccount, didMutate: Bool)? {
        guard let issuerName = snapshot.issuerName, snapshot.hasUsefulData else { return nil }
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            let now = Date()
            // Ensure account exists.
            var account: MileageAccount
            if let existingRow = try MileageAccountRow
                .filter(MileageAccountRow.CodingKeys.isDeleted == false && MileageAccountRow.CodingKeys.issuerName == issuerName)
                .fetchOne(db) {
                account = try Self.hydrateMileageAccount(row: existingRow, in: db)
            } else {
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                account = MileageAccount(
                    issuerName: issuerName,
                    programName: snapshot.programName,
                    memberNumberMasked: snapshot.memberNumberMasked ?? "",
                    tierName: snapshot.tierName ?? "",
                    lastSyncSource: .sms,
                    createdAt: now,
                    updatedAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                try MileageAccountRow(from: account).save(db)
            }

            // Idempotency check by source_message_id.
            let alreadyExists = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM mileage_events WHERE account_id = ? AND source_message_id = ?",
                arguments: [account.id.uuidString, sourceMessageID]
            ) ?? 0
            if alreadyExists > 0 {
                return (account, false)
            }

            var mutated = false
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let compactNote = String(snippet.replacingOccurrences(of: "\n", with: " ").prefix(90))

            if let balance = snapshot.availableBalance {
                let cp = MileageEvent(
                    accountID: account.id,
                    kind: .checkpoint,
                    effectiveAt: receivedAt,
                    asOf: receivedAt,
                    authoritativeValue: balance,
                    source: .sms,
                    sourceMessageID: sourceMessageID,
                    sourceLabel: "官方短信余额",
                    note: compactNote,
                    createdAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                try MileageEventRow(from: cp).insert(db)
                account.events.insert(cp, at: 0)
                mutated = true
            } else if let delta = snapshot.signedDelta {
                let ev = MileageEvent(
                    accountID: account.id,
                    kind: .delta,
                    effectiveAt: receivedAt,
                    signedDelta: delta,
                    source: .sms,
                    sourceMessageID: sourceMessageID,
                    sourceLabel: delta >= 0 ? "短信入账" : "短信扣减",
                    note: compactNote,
                    createdAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                try MileageEventRow(from: ev).insert(db)
                account.events.insert(ev, at: 0)
                mutated = true
            }

            if !snapshot.expiringBatches.isEmpty {
                for parsed in snapshot.expiringBatches where parsed.milesAmount > 0 {
                    try Self.upsertParsedExpiryBatch(
                        parsed,
                        accountID: account.id,
                        source: .sms,
                        now: now,
                        in: db
                    )
                    mutated = true
                }
            }

            if mutated {
                if let tier = snapshot.tierName, !tier.isEmpty { account.tierName = tier }
                if let masked = snapshot.memberNumberMasked, !masked.isEmpty { account.memberNumberMasked = masked }
                if snapshot.signedDelta != nil || snapshot.availableBalance != nil {
                    if account.lastActivityAt == nil || receivedAt > (account.lastActivityAt ?? .distantPast) {
                        account.lastActivityAt = receivedAt
                    }
                }
                account.recomputeDerivedBalance()
                account.lastSyncSource = .sms
                account.updatedAt = now
                account.hlcTimestamp = hlc.encodedString
                try MileageAccountRow(from: account).save(db)
            }

            let finalAccount = try Self.hydrateMileageAccount(id: account.id, in: db) ?? account
            return (finalAccount, mutated)
        }
    }

    @discardableResult
    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) async throws -> MileageAccount {
        let nodeID = self.nodeID
        return try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE mileage_events SET is_excluded = ?, hlc_timestamp = ? WHERE id = ? AND account_id = ?",
                arguments: [isExcluded ? 1 : 0, hlc.encodedString, eventID.uuidString, accountID.uuidString]
            )
            guard var account = try Self.hydrateMileageAccount(id: accountID, in: db) else {
                throw DealRepositoryError.dealNotFound(accountID)
            }
            account.recomputeDerivedBalance()
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)
            return account
        }
    }

    public func upsertMileageExpiryBatch(_ batch: MileageExpiryBatch) async throws {
        try await dbPool.write { db in
            try MileageExpiryBatchRow(from: batch).save(db)
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, batch.accountID.uuidString]
            )
        }
    }

    public func setMileageExpiryBatchResolved(batchID: UUID, accountID: UUID, isResolved: Bool) async throws {
        try await dbPool.write { db in
            let now = Date().timeIntervalSince1970
            try db.execute(
                sql: "UPDATE mileage_expiry_batches SET is_resolved = ?, updated_at = ? WHERE id = ? AND account_id = ?",
                arguments: [isResolved ? 1 : 0, now, batchID.uuidString, accountID.uuidString]
            )
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ? WHERE id = ?",
                arguments: [now, accountID.uuidString]
            )
        }
    }

    public func deleteMileageExpiryBatch(batchID: UUID, accountID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "DELETE FROM mileage_expiry_batches WHERE id = ? AND account_id = ?",
                arguments: [batchID.uuidString, accountID.uuidString]
            )
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, accountID.uuidString]
            )
        }
    }

    // MARK: - Internal Hydration Helpers

    private static func upsertParsedExpiryBatch(
        _ parsed: ParsedMileageExpiryBatch,
        accountID: UUID,
        source: MileageSyncSource,
        now: Date,
        in db: Database
    ) throws {
        let cal = CampaignCalendar.isoCalendar()
        let comps = cal.dateComponents([.year, .month, .day], from: parsed.expireDate)
        let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        // Deterministic UUID per (accountID, expireDay) so repeated WebView/SMS refreshes update in place without duplicates!
        let batchID = CampaignCalendar.deterministicCycleID(dealID: accountID, periodKey: "mileage-exp-\(dayKey)")
        let batch = MileageExpiryBatch(
            id: batchID,
            accountID: accountID,
            expireDate: parsed.expireDate,
            milesAmount: parsed.milesAmount,
            source: source,
            isResolved: false,
            note: parsed.note,
            updatedAt: now
        )
        try MileageExpiryBatchRow(from: batch).save(db)
    }

    internal static func fetchMileageAccounts(in db: Database) throws -> [MileageAccount] {
        let rows = try MileageAccountRow
            .filter(MileageAccountRow.CodingKeys.isDeleted == false)
            .order(MileageAccountRow.CodingKeys.createdAt.asc)
            .fetchAll(db)
        return try rows.map { try hydrateMileageAccount(row: $0, in: db) }
    }

    private static func hydrateMileageAccount(id: UUID, in db: Database) throws -> MileageAccount? {
        guard let row = try MileageAccountRow
            .filter(MileageAccountRow.CodingKeys.id == id.uuidString)
            .fetchOne(db) else {
            return nil
        }
        return try hydrateMileageAccount(row: row, in: db)
    }

    private static func hydrateMileageAccount(row: MileageAccountRow, in db: Database) throws -> MileageAccount {
        let batchRows = try MileageExpiryBatchRow
            .filter(MileageExpiryBatchRow.CodingKeys.accountID == row.id.uuidString)
            .order(MileageExpiryBatchRow.CodingKeys.expireDate.asc)
            .fetchAll(db)
        let batches = batchRows.map {
            MileageExpiryBatch(
                id: $0.id,
                accountID: $0.accountID,
                expireDate: $0.expireDate,
                milesAmount: $0.milesAmount,
                source: MileageSyncSource(rawValue: $0.source) ?? .manual,
                isResolved: $0.isResolved,
                note: $0.note,
                updatedAt: $0.updatedAt
            )
        }

        let eventRows = try MileageEventRow
            .filter(MileageEventRow.CodingKeys.accountID == row.id.uuidString)
            .order(MileageEventRow.CodingKeys.effectiveAt.desc)
            .fetchAll(db)
        let events = eventRows.map {
            MileageEvent(
                id: $0.id,
                accountID: $0.accountID,
                kind: ProgressEventKind(rawValue: $0.kind) ?? .delta,
                effectiveAt: $0.effectiveAt,
                asOf: $0.asOf,
                signedDelta: $0.signedDelta,
                authoritativeValue: $0.authoritativeValue,
                source: MileageSyncSource(rawValue: $0.source) ?? .manual,
                sourceMessageID: $0.sourceMessageID,
                sourceLabel: $0.sourceLabel,
                note: $0.note,
                isExcluded: $0.isExcluded,
                createdAt: $0.createdAt,
                hlcTimestamp: $0.hlcTimestamp
            )
        }

        var account = MileageAccount(
            id: row.id,
            issuerName: row.issuerName,
            programName: row.programName,
            unitLabel: row.unitLabel,
            memberNumberMasked: row.memberNumberMasked,
            tierName: row.tierName,
            expiryPolicy: MileageExpiryPolicy(rawValue: row.expiryPolicy) ?? .fixedPerBatch,
            expiryMonths: row.expiryMonths,
            verifiedBalance: row.verifiedBalance,
            verifiedAsOf: row.verifiedAsOf,
            estimatedDelta: row.estimatedDelta,
            currentBalance: row.currentBalance,
            lastActivityAt: row.lastActivityAt,
            lastSyncSource: MileageSyncSource(rawValue: row.lastSyncSource) ?? .manual,
            sessionStatus: MileageSessionStatus(rawValue: row.sessionStatus) ?? .unlinked,
            notes: row.notes,
            batches: batches,
            events: events,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            hlcTimestamp: row.hlcTimestamp,
            isDeleted: row.isDeleted
        )
        if !events.isEmpty {
            account.recomputeDerivedBalance()
        }
        return account
    }
}
