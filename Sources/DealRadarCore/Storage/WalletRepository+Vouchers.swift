import Foundation
import GRDB

extension WalletRepository {
    // MARK: - Single-Mac Atomic Voucher Groups

    /// Projects single-Mac atomic voucher groups replicated across all surviving members.
    /// Does not mutate persisted `storedCode`/`storedExpiry`, usage logs, or wallet counts.
    static func projectVoucherGroups(_ rows: [EntitlementRecord]) -> [EntitlementRecord] {
        let grouped = rows.filter { $0.family == .voucherInstance && $0.deletedAt == nil && $0.metadataJSON.contains("\"voucherGroup\"") }
        guard !grouped.isEmpty else { return rows }
        let positions = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].id, $0) })
        var bestByMembers: [[String]: (batch: String?, group: RewardMetadata.VoucherGroup)] = [:]
        for row in grouped {
            guard let group = row.rewardMetadata.voucherGroup, !group.members.isEmpty,
                  group.members.contains(row.id) else { continue }
            if let existing = bestByMembers[group.members] {
                if group.revision > existing.group.revision {
                    bestByMembers[group.members] = (row.issuanceBatchId, group)
                }
            } else {
                bestByMembers[group.members] = (row.issuanceBatchId, group)
            }
        }
        var result = rows
        for (members, entry) in bestByMembers {
            let group = entry.group
            let indices = members.compactMap { positions[$0] }
            guard indices.count == members.count, indices.allSatisfy({
                rows[$0].issuanceBatchId == entry.batch && rows[$0].storedCode == nil && rows[$0].deletedAt == nil
            }) else { continue }
            let remaining = group.remaining
            for index in indices {
                let code = group.assignments[rows[index].id]
                let dates = code.flatMap { group.expiriesByCode?[$0] } ?? []
                result[index].voucherView = .init(
                    revision: group.revision,
                    members: group.members,
                    code: code,
                    expiry: dates.count == 1 ? dates.first : nil,
                    pairing: code == nil ? remaining : nil
                )
            }
        }
        return result
    }

    /// Blocks duplicate-SMS resurrection of an explicitly known deleted credential while any
    /// surviving member of the same issuance/campaign group still exists.
    static func retiredVoucherGroupHost(for rec: EntitlementRecord, in db: Database) throws -> EntitlementRecord? {
        guard rec.family == .voucherInstance, let code = nonEmpty(rec.credentialCode) else { return nil }
        let rows = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements
            WHERE deleted_at IS NULL AND family = ? AND canonical_issuer = ?
              AND instr(metadata_json, '"voucherGroup"') > 0
              AND instr(metadata_json, '"retiredCodes"') > 0
              AND EXISTS (
                  SELECT 1 FROM json_each(metadata_json, '$.voucherGroup.retiredCodes') WHERE value = ?
              )
            """, arguments: [WalletFamily.voucherInstance.rawValue, rec.canonicalIssuer, code])
        guard !rows.isEmpty else { return nil }
        let incomingHoldings = try effectiveHoldings(for: rec, in: db)
        return try rows.first { row in
            if let b1 = nonEmpty(rec.issuanceBatchId), let b2 = nonEmpty(row.issuanceBatchId), b1 == b2 {
                return true
            }
            guard scopeCompatible(row.periodKey, rec.periodKey) else { return false }
            let rowHoldings = try effectiveHoldings(for: row, in: db)
            guard holdingsCompatible(rowHoldings, incomingHoldings) else { return false }
            if let o1 = nonEmpty(rec.linkedOfferId), let o2 = nonEmpty(row.linkedOfferId) {
                return o1 == o2
            }
            return row.linkedOfferId == nil && rec.linkedOfferId == nil
                && row.title == rec.title && row.valueDisplay == rec.valueDisplay
        }
    }

    /// Writes the authoritative voucher group snapshot atomically onto every surviving active member.
    private static func persistVoucherGroup(_ group: RewardMetadata.VoucherGroup, to rows: [EntitlementRecord], in db: Database) throws {
        for var row in rows {
            row.rewardMetadata.voucherGroup = group
            try row.update(db)
        }
    }

    /// Supplements candidate codes and code-specific expiry evidence across all surviving members
    /// without resurrecting explicitly retired codes.
    static func supplementVoucherGroup(_ evidence: RewardMetadata.VoucherGroup, in db: Database, now: String) throws {
        guard !evidence.members.isEmpty else { return }
        let rows = try EntitlementRecord.fetchAll(db, keys: evidence.members)
            .filter { $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil }
            .sorted { $0.id < $1.id }
        guard rows.count == evidence.members.count else { return }
        let existingGroups = rows.compactMap { $0.rewardMetadata.voucherGroup }
        var current = existingGroups.max(by: { $0.revision < $1.revision }) ?? .init(members: evidence.members.sorted())
        guard current.members == evidence.members.sorted() else { return }
        let before = current
        if evidence.hadUnassignedDeletion == true {
            current.hadUnassignedDeletion = true
        }
        for code in evidence.codes {
            current.observe(code, expiry: nil)
            for date in evidence.expiriesByCode?[code] ?? [] {
                current.observe(code, expiry: date)
            }
        }
        for (code, dates) in evidence.expiriesByCode ?? [:] {
            for date in dates {
                current.observe(code, expiry: date)
            }
        }
        let allSynced = rows.allSatisfy { $0.rewardMetadata.voucherGroup == current }
        guard current != before || !allSynced else { return }
        if current != before {
            current.revision += 1
        }
        try persistVoucherGroup(current, to: rows, in: db)
    }

    /// Save a complete decision on the same owner for every step, including the final pair.
    public func pairVoucherCode(_ code: String, basedOn base: EntitlementRecord,
                                now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard let view = base.voucherView,
                  let remaining = view.pairing, remaining.codes.contains(code), remaining.entitlementIDs.contains(base.id)
            else { throw WriteConflict.stale("credential") }
            let rows = try EntitlementRecord.fetchAll(db, keys: view.members)
                .sorted { $0.id < $1.id }
            guard rows.count == view.members.count, rows.allSatisfy({
                $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil && $0.issuanceBatchId == base.issuanceBatchId
            }), rows.first(where: { $0.id == base.id })?.state == base.state,
                  var group = rows.compactMap({ $0.rewardMetadata.voucherGroup }).max(by: { $0.revision < $1.revision }),
                  group.revision == view.revision,
                  group.members == view.members,
                  group.remaining == remaining
            else { throw WriteConflict.stale("credential") }
            group.assignments[base.id] = code
            // Only auto-deduce the final 1-to-1 pair during explicit pairing when no unassigned member was deleted (1A).
            if group.hadUnassignedDeletion != true,
               let last = group.remaining, last.entitlementIDs.count == 1, last.codes.count == 1 {
                group.assignments[last.entitlementIDs[0]] = last.codes[0]
            }
            group.revision += 1
            try Self.persistVoucherGroup(group, to: rows, in: db)
        }
    }

    /// Moves an entitlement to 30-day trash. For a grouped voucher, atomically updates all
    /// surviving siblings under 1A rules (retiring an explicitly known assigned code, preserving
    /// unassigned candidates without auto-pairing).
    @discardableResult
    public func softDeleteEntitlement(id: String, now: String = ISO8601Timestamp.string()) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            if rec.family == .voucherInstance, let group = rec.rewardMetadata.voucherGroup {
                try Self.shrinkVoucherGroup(removing: rec.id, from: group, in: db)
            }
            let scopes = try Self.detachRewardLinks(for: [rec], in: db)
            Self.clearRewardLinks(on: &rec)
            rec.deletedAt = now
            try rec.update(db)
            try Self.pruneTravelProgramEntitlementLinks([rec.id], in: db, now: now)
            for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
                try Self.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
            }
            return rec
        }
    }

    /// Restores a soft-deleted entitlement from 30-day trash, rejoining any surviving voucher group.
    @discardableResult
    public func restoreEntitlement(id: String, now: String = ISO8601Timestamp.string()) throws -> EntitlementRecord {
        try db.write { db in
            guard let rec = try EntitlementRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            guard rec.deletedAt != nil else { throw WriteConflict.inactive }
            let (restored, scopes) = try Self.restoreTrashedEntitlement(rec, in: db, now: now)
            for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
                try Self.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
            }
            let refreshed = try EntitlementRecord.fetchOne(db, key: restored.id) ?? restored
            return try Self.resolved(refreshed, in: db)
        }
    }

    /// Atomically restores multiple soft-deleted entitlements from 30-day trash in a single write transaction,
    /// rejoining any surviving or co-restored voucher groups.
    @discardableResult
    public func restoreEntitlements(
        ids: [String],
        now: String = ISO8601Timestamp.string()
    ) throws -> [EntitlementRecord] {
        var seen = Set<String>()
        let orderedIDs = ids.filter { seen.insert($0).inserted }
        guard !orderedIDs.isEmpty else { return [] }
        return try db.write { db in
            let fetched = try EntitlementRecord.filter(keys: orderedIDs).fetchAll(db)
            let byID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
            let restorableIDs = orderedIDs.filter { byID[$0]?.deletedAt != nil }
            guard !restorableIDs.isEmpty else { return [] }

            // Restore members with smaller saved group snapshots first (deleted later) so full-group
            // restores reliably reconnect siblings by saved member overlap.
            let restoreOrder = restorableIDs.sorted { lhs, rhs in
                let lc = byID[lhs]?.rewardMetadata.voucherGroup?.members.count ?? 0
                let rc = byID[rhs]?.rewardMetadata.voucherGroup?.members.count ?? 0
                if lc != rc { return lc < rc }
                return lhs < rhs
            }
            var scopes = Set<RewardReconcileScope>()
            for id in restoreOrder {
                guard let existing = byID[id], existing.deletedAt != nil else { continue }
                let (_, itemScopes) = try Self.restoreTrashedEntitlement(existing, in: db, now: now)
                scopes.formUnion(itemScopes)
            }
            for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
                try Self.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
            }
            let freshRows = try EntitlementRecord.filter(keys: restorableIDs).fetchAll(db)
            let batchIDs = Array(Set(freshRows.compactMap { row -> String? in
                guard row.deletedAt == nil, row.storedCode == nil, row.rewardMetadata.voucherGroup != nil else { return nil }
                return Self.nonEmpty(row.issuanceBatchId)
            }))
            var projectedByID = Dictionary(uniqueKeysWithValues: freshRows.map { ($0.id, $0) })
            if !batchIDs.isEmpty {
                let siblings = try EntitlementRecord
                    .filter(batchIDs.contains(Column("issuance_batch_id")) && Column("deleted_at") == nil)
                    .fetchAll(db)
                for resolvedRow in Self.projectVoucherGroups(siblings) {
                    projectedByID[resolvedRow.id] = resolvedRow
                }
            }
            return restorableIDs.compactMap { projectedByID[$0] }
        }
    }

    private static func restoreTrashedEntitlement(
        _ record: EntitlementRecord,
        in db: Database,
        now: String
    ) throws -> (EntitlementRecord, Set<RewardReconcileScope>) {
        var rec = record
        rec.deletedAt = nil
        try Self.pruneStaleRewardLinks(on: &rec, in: db)
        var scopes = Set<RewardReconcileScope>()
        if let offer = nonEmpty(rec.linkedOfferId), let period = nonEmpty(rec.periodKey) {
            scopes.insert(RewardReconcileScope(offerId: offer, periodKey: period))
        }
        if rec.family == .voucherInstance, let savedGroup = rec.rewardMetadata.voucherGroup,
           let batch = rec.issuanceBatchId {
            let savedMembers = Set(savedGroup.members)
            let activeSiblings = try EntitlementRecord
                .filter(Column("issuance_batch_id") == batch && Column("deleted_at") == nil && Column("id") != rec.id)
                .fetchAll(db)
                .filter { sibling in
                    guard sibling.family == .voucherInstance,
                          sibling.storedCode == nil,
                          let siblingGroup = sibling.rewardMetadata.voucherGroup else {
                        return false
                    }
                    return savedMembers.contains(sibling.id)
                        || !savedMembers.isDisjoint(with: siblingGroup.members)
                        || siblingGroup.members.contains(rec.id)
                }
            if var liveGroup = activeSiblings.compactMap({ $0.rewardMetadata.voucherGroup }).max(by: { $0.revision < $1.revision }) {
                liveGroup.members = Set(liveGroup.members + [rec.id]).sorted()
                if let priorCode = savedGroup.assignments[rec.id],
                   (liveGroup.retiredCodeSet.contains(priorCode) || liveGroup.codes.contains(priorCode)),
                   !liveGroup.assignments.values.contains(priorCode) {
                    liveGroup.unretireCode(priorCode)
                    liveGroup.observe(priorCode, expiry: nil)
                    for date in savedGroup.expiriesByCode?[priorCode] ?? [] {
                        liveGroup.observe(priorCode, expiry: date)
                    }
                    liveGroup.assignments[rec.id] = priorCode
                }
                liveGroup.revision += 1
                rec.rewardMetadata.voucherGroup = liveGroup
                try rec.update(db)
                try Self.persistVoucherGroup(liveGroup, to: activeSiblings, in: db)
                return (rec, scopes)
            } else {
                var solo = savedGroup
                solo.members = [rec.id]
                solo.assignments = solo.assignments.filter { $0.key == rec.id }
                solo.revision += 1
                rec.rewardMetadata.voucherGroup = solo
            }
        }
        try rec.update(db)
        if rec.family == .pointsMilesAccount {
            for holdingId in rec.linkedHoldingIds {
                if var holding = try HoldingRecord.fetchOne(db, key: holdingId),
                   holding.kind != .card,
                   !holding.active {
                    holding.active = true
                    holding.updatedAt = now
                    try holding.update(db)
                }
            }
        }
        return (rec, scopes)
    }

    /// Permanently hard-deletes an entitlement (Q3). Atomically shrinks any surviving voucher group
    /// under 1A rules; deleting the last member removes the group relation completely.
    /// When `attachmentStore` is provided, reclaims orphaned attachment files on disk after commit.
    public func purgeEntitlement(
        id: String,
        now: String = ISO8601Timestamp.string(),
        attachmentStore: AttachmentStore? = nil
    ) throws {
        let referencedHashes: Set<String>? = try db.write { db in
            guard try EntitlementRecord.fetchOne(db, key: id) != nil else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            try Self.purgeEntitlement(id: id, in: db, now: now)
            guard attachmentStore != nil else { return nil }
            return try DatabaseContainer.collectReferencedAttachmentHashes(in: db)
        }
        if let attachmentStore, let referencedHashes {
            try attachmentStore.reclaimUnreferencedAttachments(referencedHashes: referencedHashes)
        }
    }

    static func purgeEntitlement(id: String, in db: Database, now: String) throws {
        guard let rec = try EntitlementRecord.fetchOne(db, key: id) else { return }
        if rec.deletedAt == nil, rec.family == .voucherInstance, let group = rec.rewardMetadata.voucherGroup {
            try shrinkVoucherGroup(removing: rec.id, from: group, in: db)
        }
        let scopes = try detachRewardLinks(for: [rec], in: db)
        try ReceiptFact.retire(entitlementID: rec.id, in: db)
        try pruneTravelProgramEntitlementLinks([rec.id], in: db, now: now)
        try rec.delete(db)
        for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
            try reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
        }
    }

    static func pruneTravelProgramEntitlementLinks(
        _ entitlementIds: [String],
        in db: Database,
        now: String
    ) throws {
        let targets = Set(entitlementIds)
        guard !targets.isEmpty else { return }
        let programs = try TravelProgramRecord
            .filter(sql: "linked_entitlement_ids_json != '[]'")
            .fetchAll(db)
        for var prog in programs {
            let existing = prog.linkedEntitlementIds
            let filtered = existing.filter { !targets.contains($0) }
            if filtered.count != existing.count {
                prog.linkedEntitlementIds = filtered
                prog.updatedAt = now
                try prog.update(db)
            }
        }
    }

    private static func shrinkVoucherGroup(
        removing removedID: String,
        from group: RewardMetadata.VoucherGroup,
        in db: Database
    ) throws {
        let survivorIDs = group.members.filter { $0 != removedID }.sorted()
        guard !survivorIDs.isEmpty else { return }
        let survivors = try EntitlementRecord.fetchAll(db, keys: survivorIDs)
            .filter { $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil }
            .sorted { $0.id < $1.id }
        guard !survivors.isEmpty else { return }
        var next = survivors.compactMap { $0.rewardMetadata.voucherGroup }.max(by: { $0.revision < $1.revision }) ?? group
        next.members = survivors.map(\.id)
        if let assignedCode = next.assignments.removeValue(forKey: removedID) ?? group.assignments[removedID] {
            next.retireCode(assignedCode)
        } else {
            // Strict 1A: unassigned candidates remain with the surviving group, never auto-paired.
            next.hadUnassignedDeletion = true
        }
        next.revision += 1
        try persistVoucherGroup(next, to: survivors, in: db)
    }
}
