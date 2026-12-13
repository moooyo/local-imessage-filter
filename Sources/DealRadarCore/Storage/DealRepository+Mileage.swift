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

    public func loadMileageAccounts(includeDeleted: Bool = false) async throws -> [MileageAccount] {
        try await dbPool.read { db in
            try Self.fetchMileageAccounts(in: db, includeDeleted: includeDeleted)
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

    // MARK: - Writes & Seeding (Mark Sync Dirty & Broadcast Post-Commit)

    /// Idempotently creates accounts for any preset airlines not yet tracked by the user,
    /// using deterministic UUIDs so independent Mac + iPhone seeding converges to identical CloudKit records.
    @discardableResult
    public func seedPresetMileageAccounts(_ presets: [AirlineMileageProgramPreset]) async throws -> [MileageAccount] {
        let nodeID = self.nodeID
        let created: [MileageAccount] = try await dbPool.write { db in
            let now = Date()
            var out: [MileageAccount] = []
            for preset in presets {
                let deterministicID = AirlineMileageCatalog.deterministicAccountID(for: preset.issuerName)
                if let existingRow = try MileageAccountRow
                    .filter(
                        MileageAccountRow.CodingKeys.id == deterministicID.uuidString
                            || MileageAccountRow.CodingKeys.issuerName == preset.issuerName
                    )
                    .fetchOne(db) {
                    if !existingRow.isDeleted {
                        continue
                    }
                    // Re-activating a previously soft-deleted preset account preserves historical ledger events & batches.
                    var restored = try Self.hydrateMileageAccount(row: existingRow, in: db)
                    let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                    restored.isDeleted = false
                    restored.updatedAt = now
                    restored.hlcTimestamp = hlc.encodedString
                    if !restored.events.isEmpty {
                        restored.recomputeDerivedBalance()
                    }
                    try MileageAccountRow(from: restored).save(db)
                    try Self.markMileageDirty(accountID: restored.id, dirty: true, in: db)
                    out.append(restored)
                    continue
                }
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                let account = MileageAccount(
                    id: deterministicID,
                    issuerName: preset.issuerName,
                    programName: preset.programName,
                    unitLabel: preset.unitLabel,
                    expiryPolicy: preset.expiryPolicy,
                    expiryMonths: preset.expiryMonths,
                    createdAt: now,
                    updatedAt: now,
                    hlcTimestamp: hlc.encodedString,
                    isDeleted: false
                )
                try MileageAccountRow(from: account).save(db)
                try Self.markMileageDirty(accountID: account.id, dirty: true, in: db)
                out.append(account)
            }
            return out
        }
        if !created.isEmpty {
            broadcast(.mileageAccountsChanged(ids: created.map(\.id), origin: .localUser))
        }
        return created
    }

    @discardableResult
    public func upsertMileageAccount(_ account: MileageAccount) async throws -> MileageAccount {
        let nodeID = self.nodeID
        let saved: MileageAccount = try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            var copy = account
            copy.updatedAt = now
            copy.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: copy).save(db)
            try Self.markMileageDirty(accountID: copy.id, dirty: true, in: db)
            return try Self.hydrateMileageAccount(id: copy.id, in: db) ?? copy
        }
        broadcast(.mileageAccountsChanged(ids: [saved.id], origin: .localUser))
        return saved
    }

    public func softDeleteMileageAccount(
        id: UUID,
        markSyncDirty: Bool = true,
        origin: ChangeOrigin = .localUser
    ) async throws {
        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE mileage_accounts SET is_deleted = 1, updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, id.uuidString]
            )
            try Self.markMileageDirty(accountID: id, dirty: markSyncDirty, in: db)
        }
        broadcast(.mileageAccountsChanged(ids: [id], origin: origin))
    }

    /// Strictly machine-local WebKit session status update (never marks CloudKit dirty).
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
        qualifyingSegments: Double? = nil,
        qualifyingMiles: Double? = nil,
        expiringBatches: [ParsedMileageExpiryBatch] = [],
        replaceBatchesFromSameSource: Bool = false,
        note: String = "",
        sourceLabel: String = ""
    ) async throws -> MileageAccount {
        let nodeID = self.nodeID
        let updated: MileageAccount = try await dbPool.write { db in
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
            let previousVerified = account.verifiedBalance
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
            if let qualifyingSegments, qualifyingSegments.isFinite, qualifyingSegments >= 0 {
                account.qualifyingSegments = qualifyingSegments
            }
            if let qualifyingMiles, qualifyingMiles.isFinite, qualifyingMiles >= 0 {
                account.qualifyingMiles = qualifyingMiles
            }
            let truncatedAsOf = CampaignProgressEvent.truncateToWholeSecond(asOf)
            if account.lastActivityAt == nil || (truncatedAsOf > (account.lastActivityAt ?? .distantPast) && abs(balance - previousVerified) > 0.5) {
                account.lastActivityAt = truncatedAsOf
            }
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)

            if !expiringBatches.isEmpty {
                if replaceBatchesFromSameSource {
                    let softDeleteTime = CampaignProgressEvent.truncateToWholeSecond(now)
                    try db.execute(
                        sql: "UPDATE mileage_expiry_batches SET is_deleted = 1, updated_at = ? WHERE account_id = ? AND source = ? AND is_resolved = 0 AND is_deleted = 0",
                        arguments: [softDeleteTime.timeIntervalSince1970, accountID.uuidString, source.rawValue]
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

            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
            return try Self.hydrateMileageAccount(id: accountID, in: db) ?? account
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
        return updated
    }

    /// Updates qualifying flight segments and/or qualifying miles independently when a snapshot
    /// reports elite qualification progress without a new spendable mileage balance checkpoint.
    @discardableResult
    public func updateMileageQualification(
        accountID: UUID,
        qualifyingSegments: Double? = nil,
        qualifyingMiles: Double? = nil,
        tierName: String? = nil,
        memberNumberMasked: String? = nil,
        source: MileageSyncSource
    ) async throws -> MileageAccount {
        let nodeID = self.nodeID
        let updated: MileageAccount = try await dbPool.write { db in
            guard var account = try Self.hydrateMileageAccount(id: accountID, in: db) else {
                throw DealRepositoryError.dealNotFound(accountID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            if let qualifyingSegments, qualifyingSegments.isFinite, qualifyingSegments >= 0 {
                account.qualifyingSegments = qualifyingSegments
            }
            if let qualifyingMiles, qualifyingMiles.isFinite, qualifyingMiles >= 0 {
                account.qualifyingMiles = qualifyingMiles
            }
            if let tierName, !tierName.isEmpty {
                account.tierName = tierName
            }
            if let memberNumberMasked, !memberNumberMasked.isEmpty {
                account.memberNumberMasked = memberNumberMasked
            }
            account.lastSyncSource = source
            if source == .webview {
                account.sessionStatus = .active
            }
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)
            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
            return try Self.hydrateMileageAccount(id: accountID, in: db) ?? account
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
        return updated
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
        let outcome: (account: MileageAccount, inserted: Bool) = try await dbPool.write { db in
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
            let eventID: UUID = {
                if let msgID = sourceMessageID, !msgID.isEmpty {
                    return MileageEvent.deterministicSMSID(accountID: accountID, sourceMessageID: msgID)
                }
                return UUID()
            }()
            let event = MileageEvent(
                id: eventID,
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
            let truncatedEffectiveAt = CampaignProgressEvent.truncateToWholeSecond(effectiveAt)
            if account.lastActivityAt == nil || truncatedEffectiveAt > (account.lastActivityAt ?? .distantPast) {
                account.lastActivityAt = truncatedEffectiveAt
            }
            account.lastSyncSource = source
            account.updatedAt = now
            account.hlcTimestamp = hlc.encodedString
            try MileageAccountRow(from: account).save(db)
            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
            let hydrated = try Self.hydrateMileageAccount(id: accountID, in: db) ?? account
            return (hydrated, true)
        }
        if outcome.inserted {
            broadcast(.mileageAccountsChanged(ids: [accountID], origin: source == .sms ? .localIngestion : .localUser))
        }
        return outcome
    }

    /// Ingests a parsed airline SMS snapshot into the matching account (creating the preset account automatically
    /// with a deterministic UUID if it's a recognized airline), idempotently by `sourceMessageID`.
    @discardableResult
    public func ingestAirlineMileageSMS(
        snapshot: ParsedMileageSnapshot,
        sourceMessageID: String,
        receivedAt: Date,
        snippet: String
    ) async throws -> (account: MileageAccount, didMutate: Bool)? {
        guard let issuerName = snapshot.issuerName, snapshot.hasUsefulData else { return nil }
        let nodeID = self.nodeID
        let outcome: (account: MileageAccount, didMutate: Bool) = try await dbPool.write { db in
            let now = Date()
            let deterministicID = AirlineMileageCatalog.deterministicAccountID(for: issuerName)
            var account: MileageAccount
            var isNewAccount = false
            if let existingRow = try MileageAccountRow
                .filter(
                    MileageAccountRow.CodingKeys.issuerName == issuerName
                        || MileageAccountRow.CodingKeys.id == deterministicID.uuidString
                )
                .fetchOne(db) {
                let hydrated = try Self.hydrateMileageAccount(row: existingRow, in: db)
                // Respect user's explicit deletion: background SMS rescans must never silently resurrect a deleted airline.
                if existingRow.isDeleted {
                    return (hydrated, false)
                }
                account = hydrated
            } else {
                isNewAccount = true
                account = MileageAccount(
                    id: deterministicID,
                    issuerName: issuerName,
                    programName: snapshot.programName,
                    memberNumberMasked: snapshot.memberNumberMasked ?? "",
                    tierName: snapshot.tierName ?? "",
                    lastSyncSource: .sms,
                    createdAt: now,
                    updatedAt: now
                )
            }

            let seenKey = "mileage_sms_seen:\(account.id.uuidString):\(sourceMessageID)"
            let alreadyEventExists = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM mileage_events WHERE account_id = ? AND source_message_id = ?",
                arguments: [account.id.uuidString, sourceMessageID]
            ) ?? 0
            let alreadySeenExpirySMS = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM kv_store WHERE key = ?",
                arguments: [seenKey]
            ) ?? 0
            if alreadyEventExists > 0 || alreadySeenExpirySMS > 0 {
                return (account, false)
            }

            var mutated = false
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let compactNote = String(snippet.replacingOccurrences(of: "\n", with: " ").prefix(90))
            let smsEventID = MileageEvent.deterministicSMSID(accountID: account.id, sourceMessageID: sourceMessageID)

            // Ensure parent row exists before inserting child events/batches when creating a brand-new account.
            func ensureAccountRowInserted() throws {
                if isNewAccount {
                    account.hlcTimestamp = hlc.encodedString
                    try MileageAccountRow(from: account).save(db)
                    isNewAccount = false
                }
            }

            if let balance = snapshot.availableBalance {
                try ensureAccountRowInserted()
                let cp = MileageEvent(
                    id: smsEventID,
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
                try ensureAccountRowInserted()
                let ev = MileageEvent(
                    id: smsEventID,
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
                    try ensureAccountRowInserted()
                    let batchChanged = try Self.upsertParsedExpiryBatch(
                        parsed,
                        accountID: account.id,
                        source: .sms,
                        now: now,
                        in: db
                    )
                    if batchChanged {
                        mutated = true
                    }
                }
                if snapshot.availableBalance == nil && snapshot.signedDelta == nil {
                    try db.execute(
                        sql: "INSERT INTO kv_store (key, value, updated_at) VALUES (?, '1', ?) ON CONFLICT(key) DO UPDATE SET value = '1', updated_at = excluded.updated_at",
                        arguments: [seenKey, now.timeIntervalSince1970]
                    )
                }
            }

            if mutated {
                if let tier = snapshot.tierName, !tier.isEmpty { account.tierName = tier }
                if let masked = snapshot.memberNumberMasked, !masked.isEmpty { account.memberNumberMasked = masked }
                if snapshot.signedDelta != nil || snapshot.availableBalance != nil {
                    let truncatedReceivedAt = CampaignProgressEvent.truncateToWholeSecond(receivedAt)
                    if account.lastActivityAt == nil || truncatedReceivedAt > (account.lastActivityAt ?? .distantPast) {
                        account.lastActivityAt = truncatedReceivedAt
                    }
                }
                account.recomputeDerivedBalance()
                account.lastSyncSource = .sms
                account.updatedAt = now
                account.hlcTimestamp = hlc.encodedString
                try MileageAccountRow(from: account).save(db)
                try Self.markMileageDirty(accountID: account.id, dirty: true, in: db)
            }

            let finalAccount = try Self.hydrateMileageAccount(id: account.id, in: db) ?? account
            return (finalAccount, mutated)
        }
        if outcome.didMutate {
            broadcast(.mileageAccountsChanged(ids: [outcome.account.id], origin: .localIngestion))
        }
        return outcome
    }

    @discardableResult
    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) async throws -> MileageAccount {
        let nodeID = self.nodeID
        let updated: MileageAccount = try await dbPool.write { db in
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
            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
            return account
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
        return updated
    }

    public func upsertMileageExpiryBatch(_ batch: MileageExpiryBatch) async throws {
        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try MileageExpiryBatchRow(from: batch).save(db)
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, batch.accountID.uuidString]
            )
            try Self.markMileageDirty(accountID: batch.accountID, dirty: true, in: db)
        }
        broadcast(.mileageAccountsChanged(ids: [batch.accountID], origin: .localUser))
    }

    /// Upserts parsed expiry batches using deterministic per-day UUIDs (matching WebView/SMS/screenshot imports)
    /// so repeated expiry-only imports never duplicate batches or double-count expiring miles.
    @discardableResult
    public func upsertParsedMileageExpiryBatches(
        _ parsedBatches: [ParsedMileageExpiryBatch],
        accountID: UUID,
        source: MileageSyncSource,
        replaceBatchesFromSameSource: Bool = false
    ) async throws -> MileageAccount {
        let nodeID = self.nodeID
        let updated: MileageAccount = try await dbPool.write { db in
            guard let existing = try Self.hydrateMileageAccount(id: accountID, in: db) else {
                throw DealRepositoryError.dealNotFound(accountID)
            }
            let valid = parsedBatches.filter { $0.milesAmount > 0 }
            guard !valid.isEmpty else { return existing }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            if replaceBatchesFromSameSource {
                let softDeleteTime = CampaignProgressEvent.truncateToWholeSecond(now)
                try db.execute(
                    sql: "UPDATE mileage_expiry_batches SET is_deleted = 1, updated_at = ? WHERE account_id = ? AND source = ? AND is_resolved = 0 AND is_deleted = 0",
                    arguments: [softDeleteTime.timeIntervalSince1970, accountID.uuidString, source.rawValue]
                )
            }
            var mutated = replaceBatchesFromSameSource
            for parsed in valid {
                if try Self.upsertParsedExpiryBatch(parsed, accountID: accountID, source: source, now: now, in: db) {
                    mutated = true
                }
            }
            if mutated {
                try db.execute(
                    sql: "UPDATE mileage_accounts SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                    arguments: [now.timeIntervalSince1970, hlc.encodedString, accountID.uuidString]
                )
                try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
            }
            return try Self.hydrateMileageAccount(id: accountID, in: db) ?? existing
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
        return updated
    }

    public func setMileageExpiryBatchResolved(batchID: UUID, accountID: UUID, isResolved: Bool) async throws {
        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE mileage_expiry_batches SET is_resolved = ?, updated_at = ? WHERE id = ? AND account_id = ?",
                arguments: [isResolved ? 1 : 0, now.timeIntervalSince1970, batchID.uuidString, accountID.uuidString]
            )
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, accountID.uuidString]
            )
            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
    }

    public func deleteMileageExpiryBatch(batchID: UUID, accountID: UUID) async throws {
        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            let truncatedNow = CampaignProgressEvent.truncateToWholeSecond(now)
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE mileage_expiry_batches SET is_deleted = 1, updated_at = ? WHERE id = ? AND account_id = ?",
                arguments: [truncatedNow.timeIntervalSince1970, batchID.uuidString, accountID.uuidString]
            )
            try db.execute(
                sql: "UPDATE mileage_accounts SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, accountID.uuidString]
            )
            try Self.markMileageDirty(accountID: accountID, dirty: true, in: db)
        }
        broadcast(.mileageAccountsChanged(ids: [accountID], origin: .localUser))
    }

    // MARK: - CloudKit Sync Integration

    public func loadDirtyMileageAccountIDs() async throws -> [UUID] {
        try await dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT account_id FROM mileage_sync_state WHERE sync_dirty = 1")
                .compactMap(UUID.init(uuidString:))
        }
    }

    public func markMileageAccountsSynced(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await dbPool.write { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE mileage_sync_state SET sync_dirty = 0 WHERE account_id = ?",
                    arguments: [id.uuidString]
                )
            }
        }
    }

    /// HLC-guarded compare-and-clear for `mileage_sync_state.sync_dirty`.
    /// Preserves `sync_dirty = 1` when a concurrent local mutation advanced `mileage_accounts.hlc_timestamp`
    /// past `uploadedHLC` while the CloudKit upload was in flight. Returns account IDs that remained dirty.
    @discardableResult
    public func markMileageAccountsSynced(syncedHLCByID: [UUID: String]) async throws -> [UUID] {
        guard !syncedHLCByID.isEmpty else { return [] }
        return try await dbPool.write { db in
            var stillDirty: [UUID] = []
            for (id, uploadedHLC) in syncedHLCByID {
                let currentHLC = try String.fetchOne(
                    db,
                    sql: "SELECT hlc_timestamp FROM mileage_accounts WHERE id = ?",
                    arguments: [id.uuidString]
                )
                if HybridLogicalClock.compare(currentHLC, uploadedHLC) != .orderedDescending {
                    try db.execute(
                        sql: "UPDATE mileage_sync_state SET sync_dirty = 0 WHERE account_id = ?",
                        arguments: [id.uuidString]
                    )
                } else {
                    stillDirty.append(id)
                }
            }
            return stillDirty
        }
    }

    public func saveMileageCloudKitSystemFields(_ data: Data, for accountID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO mileage_sync_state (account_id, sync_dirty, ck_system_fields)
                VALUES (?, 0, ?)
                ON CONFLICT(account_id) DO UPDATE SET ck_system_fields = excluded.ck_system_fields
                """,
                arguments: [accountID.uuidString, data]
            )
        }
    }

    public func loadMileageCloudKitSystemFields(for accountID: UUID) async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT ck_system_fields FROM mileage_sync_state WHERE account_id = ?",
                arguments: [accountID.uuidString]
            )
        }
    }

    /// Applies a remote CloudKit `MileageAccount` via CRDT merge without triggering a push-back loop
    /// unless the merged state differs from the remote record. Preserves strictly local `sessionStatus`.
    @discardableResult
    public func applyRemoteMileageAccount(
        _ remote: MileageAccount,
        systemFields: Data? = nil
    ) async throws -> (merged: MileageAccount, needsPushBack: Bool) {
        let nodeID = self.nodeID
        let outcome: (merged: MileageAccount, needsPushBack: Bool) = try await dbPool.write { db in
            let now = Date()
            if let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
                _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC, now: now)
            }

            let local = try Self.hydrateMileageAccount(id: remote.id, in: db)
            var merged: MileageAccount
            let needsPushBack: Bool
            if let local {
                merged = MileageSyncMergeService.merge(local: local, remote: remote)
                var comparableMerged = merged
                var comparableRemote = remote
                comparableMerged.sessionStatus = .unlinked
                comparableRemote.sessionStatus = .unlinked
                comparableMerged.createdAt = CampaignProgressEvent.truncateToWholeSecond(comparableMerged.createdAt)
                comparableRemote.createdAt = CampaignProgressEvent.truncateToWholeSecond(comparableRemote.createdAt)
                comparableMerged.updatedAt = CampaignProgressEvent.truncateToWholeSecond(comparableMerged.updatedAt)
                comparableRemote.updatedAt = CampaignProgressEvent.truncateToWholeSecond(comparableRemote.updatedAt)
                comparableMerged.verifiedAsOf = comparableMerged.verifiedAsOf.map(CampaignProgressEvent.truncateToWholeSecond)
                comparableRemote.verifiedAsOf = comparableRemote.verifiedAsOf.map(CampaignProgressEvent.truncateToWholeSecond)
                comparableMerged.lastActivityAt = comparableMerged.lastActivityAt.map(CampaignProgressEvent.truncateToWholeSecond)
                comparableRemote.lastActivityAt = comparableRemote.lastActivityAt.map(CampaignProgressEvent.truncateToWholeSecond)
                comparableRemote.events.sort { lhs, rhs in
                    if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt > rhs.effectiveAt }
                    if lhs.hlcTimestamp != rhs.hlcTimestamp { return lhs.hlcTimestamp > rhs.hlcTimestamp }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                comparableRemote.batches.sort { lhs, rhs in
                    if lhs.expireDate != rhs.expireDate { return lhs.expireDate < rhs.expireDate }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                needsPushBack = (comparableMerged != comparableRemote)
            } else {
                merged = remote
                merged.sessionStatus = .unlinked
                if !merged.events.isEmpty {
                    merged.recomputeDerivedBalance()
                }
                needsPushBack = false
            }

            try MileageAccountRow(from: merged).save(db)
            // Remove any losing legacy duplicate rows sharing `source_message_id` before saving merged events
            // so `UNIQUE(account_id, source_message_id)` never throws during cross-device SMS convergence.
            let winningEventIDs = Set(merged.events.map(\.id.uuidString))
            for ev in merged.events {
                if let msgID = ev.sourceMessageID, !msgID.isEmpty {
                    try db.execute(
                        sql: "DELETE FROM mileage_events WHERE account_id = ? AND source_message_id = ? AND id != ?",
                        arguments: [merged.id.uuidString, msgID, ev.id.uuidString]
                    )
                }
                try MileageEventRow(from: ev).save(db)
            }
            if !winningEventIDs.isEmpty {
                let existingIDs = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM mileage_events WHERE account_id = ?",
                    arguments: [merged.id.uuidString]
                )
                for id in existingIDs where !winningEventIDs.contains(id) {
                    try db.execute(
                        sql: "DELETE FROM mileage_events WHERE id = ?",
                        arguments: [id]
                    )
                }
            }
            for batch in merged.batches {
                try MileageExpiryBatchRow(from: batch).save(db)
            }
            try Self.markMileageDirty(accountID: merged.id, dirty: needsPushBack, in: db)
            if let systemFields {
                try db.execute(
                    sql: "UPDATE mileage_sync_state SET ck_system_fields = ? WHERE account_id = ?",
                    arguments: [systemFields, merged.id.uuidString]
                )
            }
            let hydrated = try Self.hydrateMileageAccount(id: merged.id, in: db) ?? merged
            return (hydrated, needsPushBack)
        }
        broadcast(.mileageAccountsChanged(ids: [outcome.merged.id], origin: .remoteSync))
        return outcome
    }

    // MARK: - Internal Hydration Helpers

    private static func markMileageDirty(accountID: UUID, dirty: Bool, in db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO mileage_sync_state (account_id, sync_dirty) VALUES (?, ?)
            ON CONFLICT(account_id) DO UPDATE SET sync_dirty = excluded.sync_dirty
            """,
            arguments: [accountID.uuidString, dirty ? 1 : 0]
        )
    }

    @discardableResult
    private static func upsertParsedExpiryBatch(
        _ parsed: ParsedMileageExpiryBatch,
        accountID: UUID,
        source: MileageSyncSource,
        now: Date,
        in db: Database
    ) throws -> Bool {
        let cal = CampaignCalendar.isoCalendar()
        let comps = cal.dateComponents([.year, .month, .day], from: parsed.expireDate)
        let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        let batchID = CampaignCalendar.deterministicCycleID(dealID: accountID, periodKey: "mileage-exp-\(dayKey)")
        if let existing = try MileageExpiryBatchRow
            .filter(MileageExpiryBatchRow.CodingKeys.id == batchID.uuidString)
            .fetchOne(db),
           !existing.isDeleted,
           existing.isResolved,
           abs(existing.milesAmount - parsed.milesAmount) < 0.5 {
            // Preserve user's resolved decision when the exact same expiry batch is re-scanned.
            return false
        }
        let batch = MileageExpiryBatch(
            id: batchID,
            accountID: accountID,
            expireDate: parsed.expireDate,
            milesAmount: parsed.milesAmount,
            source: source,
            isResolved: false,
            isDeleted: false,
            note: parsed.note,
            updatedAt: now
        )
        try MileageExpiryBatchRow(from: batch).save(db)
        return true
    }

    internal static func fetchMileageAccounts(in db: Database, includeDeleted: Bool = false) throws -> [MileageAccount] {
        let rows: [MileageAccountRow]
        if includeDeleted {
            rows = try MileageAccountRow.order(MileageAccountRow.CodingKeys.createdAt.asc).fetchAll(db)
        } else {
            rows = try MileageAccountRow
                .filter(MileageAccountRow.CodingKeys.isDeleted == false)
                .order(MileageAccountRow.CodingKeys.createdAt.asc)
                .fetchAll(db)
        }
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
            .order(
                MileageExpiryBatchRow.CodingKeys.expireDate.asc,
                MileageExpiryBatchRow.CodingKeys.id.asc
            )
            .fetchAll(db)
        let batches = batchRows.map {
            MileageExpiryBatch(
                id: $0.id,
                accountID: $0.accountID,
                expireDate: $0.expireDate,
                milesAmount: $0.milesAmount,
                source: MileageSyncSource(rawValue: $0.source) ?? .manual,
                isResolved: $0.isResolved,
                isDeleted: $0.isDeleted,
                note: $0.note,
                updatedAt: $0.updatedAt
            )
        }

        let eventRows = try MileageEventRow
            .filter(MileageEventRow.CodingKeys.accountID == row.id.uuidString)
            .order(
                MileageEventRow.CodingKeys.effectiveAt.desc,
                MileageEventRow.CodingKeys.hlcTimestamp.desc,
                MileageEventRow.CodingKeys.id.asc
            )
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
            qualifyingSegments: row.qualifyingSegments,
            qualifyingMiles: row.qualifyingMiles,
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
