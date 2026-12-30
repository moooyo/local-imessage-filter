import Foundation
import GRDB

extension WalletRepository {
    // MARK: - Entitlements (Deterministic UUIDv5 for AI origin_key)

    public func fetchEntitlement(id: String) throws -> EntitlementRecord? {
        try db.read { db in
            guard let row = try EntitlementRecord.fetchOne(db, key: id) else { return nil }
            return try Self.resolved(row, in: db)
        }
    }

    static func resolved(_ row: EntitlementRecord, in db: Database) throws -> EntitlementRecord {
        guard row.family == .voucherInstance, row.storedCode == nil, row.deletedAt == nil,
              let batch = row.issuanceBatchId else { return row }
        return try resolvedBatches([batch], in: db)[row.id] ?? row
    }

    private static func resolvedBatches(_ batches: Set<String>, in db: Database) throws -> [String: EntitlementRecord] {
        let rows = try EntitlementRecord.filter(batches.contains(Column("issuance_batch_id")) && Column("deleted_at") == nil).fetchAll(db)
        return Dictionary(uniqueKeysWithValues: projectVoucherGroups(rows).map { ($0.id, $0) })
    }

    public func fetchActiveEntitlements() throws -> [EntitlementRecord] {
        try db.read { db in
            let rows = try EntitlementRecord.filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc).fetchAll(db)
            return Self.sortProjectedEntitlements(Self.projectVoucherGroups(rows))
        }
    }

    static func sortProjectedEntitlements(_ projected: [EntitlementRecord]) -> [EntitlementRecord] {
        guard projected.contains(where: { $0.voucherView?.expiry != nil }) else { return projected }
        return projected.map { (row: $0, date: $0.expiresAt) }.sorted { a, b in
            if a.date == b.date { return a.row.createdAt > b.row.createdAt }
            guard let lhs = a.date else { return false }
            guard let rhs = b.date else { return true }
            return lhs < rhs
        }.map(\.row)
    }

    enum CredentialMatch: Equatable, Sendable {
        case none
        case unique(EntitlementRecord)
        case ambiguous([EntitlementRecord])

        var candidates: [EntitlementRecord] {
            switch self {
            case .none: []
            case .unique(let row): [row]
            case .ambiguous(let rows): rows
            }
        }
    }

    enum GrantOutcome: Equatable, Sendable {
        case applied(EntitlementRecord)
        case ambiguous([EntitlementRecord])
        case retired(EntitlementRecord)
    }

    private struct CredentialEvidence: OptionSet {
        let rawValue: Int
        static let holding = Self(rawValue: 1 << 0)
        static let participation = Self(rawValue: 1 << 1)
        static let offer = Self(rawValue: 1 << 2)
        static let period = Self(rawValue: 1 << 3)
        static let amount = Self(rawValue: 1 << 4)
    }

    /// Idempotent entitlement grant: AI grants share deterministic `origin_key` and UUIDv5 `id`
    /// so re-running analysis or late attachments never creates duplicate vouchers.
    @discardableResult
    public func grantEntitlements(
        _ records: [EntitlementRecord],
        now: String = ISO8601Timestamp.string()
    ) throws -> [EntitlementRecord] {
        try db.write { db in
            let saved = try Self.grantEntitlements(records, in: db, now: now)
            let batches = Set(saved.compactMap { $0.family == .voucherInstance && $0.storedCode == nil ? $0.issuanceBatchId : nil })
            guard !batches.isEmpty else { return saved }
            let byID = try Self.resolvedBatches(batches, in: db)
            return saved.map { byID[$0.id] ?? $0 }
        }
    }

    static func grantEntitlements(
        _ records: [EntitlementRecord], in db: Database, now: String
    ) throws -> [EntitlementRecord] {
        try grantEntitlementsResolvingAmbiguity(records, in: db, now: now).compactMap { outcome in
            switch outcome {
            case .applied(let row): return row
            case .retired: return nil
            case .ambiguous: throw WriteConflict.stale("credential")
            }
        }
    }

    /// Grants entitlements one-by-one without rolling back the batch when a record hits an
    /// ambiguous credential match; returns `.ambiguous(candidates)` for that slot while
    /// persisting and reconciling all unambiguous grants.
    static func grantEntitlementsResolvingAmbiguity(
        _ records: [EntitlementRecord],
        in db: Database,
        now: String
    ) throws -> [GrantOutcome] {
        var outcomes: [GrantOutcome] = []
        var appliedRows: [EntitlementRecord] = []
        var appliedIndices: [Int] = []
        outcomes.reserveCapacity(records.count)

        for raw in records {
            var rec = raw
            rec.canonicalIssuer = IssuerRegistry.canonicalName(for: rec.issuer)
            rec.voucherView = nil
            rec.storedCode = nonEmpty(rec.storedCode)
            rec.periodKey = nonEmpty(rec.periodKey)
            if let originKey = rec.originKey, !originKey.isEmpty {
                rec.id = DeterministicUUID.entitlementID(originKey: originKey)
            }
            let outcome = try applySingleGrant(rec, in: db, now: now)
            if case .applied(let saved) = outcome {
                appliedIndices.append(outcomes.count)
                appliedRows.append(saved)
            }
            outcomes.append(outcome)
        }

        if !appliedRows.isEmpty {
            try reconcileRewardLifecycle(for: &appliedRows, in: db, now: now)
            for (idx, row) in zip(appliedIndices, appliedRows) {
                outcomes[idx] = .applied(row)
            }
        }
        return outcomes
    }

    /// Checks whether assigning a late `credentialCode` from `incoming` onto `existing`
    /// conflicts with another compatible voucher under the exact same scope rules as grant matching.
    /// Returns `.none` when legal (e.g., different card or different amount sharing the same code).
    static func lateCredentialMatch(
        applying incoming: EntitlementRecord,
        to existing: EntitlementRecord,
        in db: Database
    ) throws -> CredentialMatch {
        guard !existing.isFieldLocked("credential_code"),
              nonEmpty(existing.credentialCode) == nil,
              let code = nonEmpty(incoming.credentialCode) else {
            return .none
        }
        var proposed = existing
        proposed.canonicalIssuer = IssuerRegistry.canonicalName(for: existing.issuer)
        proposed.credentialCode = code
        fillMissingScopeFields(&proposed, from: incoming)
        return try matchCredentialEntitlement(for: proposed, excludingId: existing.id, in: db)
    }

    private static func fillMissingScopeFields(_ target: inout EntitlementRecord, from incoming: EntitlementRecord) {
        if target.linkedOfferId == nil { target.linkedOfferId = nonEmpty(incoming.linkedOfferId) }
        if target.linkedParticipationId == nil { target.linkedParticipationId = nonEmpty(incoming.linkedParticipationId) }
        if target.periodKey == nil { target.periodKey = nonEmpty(incoming.periodKey) }
        if target.linkedHoldingIds.isEmpty, !incoming.linkedHoldingIds.isEmpty {
            let hasHistoricalLinks = !target.unlinkedHoldingIds.isEmpty
            let poolScopeLocked = target.family == .allowancePool
                && target.rewardMetadata.allowanceEligibility != nil
            if !hasHistoricalLinks && !poolScopeLocked {
                let unblocked = incoming.linkedHoldingIds.compactMap(nonEmpty)
                if !unblocked.isEmpty {
                    target.linkedHoldingIds = Array(Set(unblocked)).sorted()
                }
            }
        }
        if target.family != .pointsMilesAccount {
            var meta = target.rewardMetadata
            let incMeta = incoming.rewardMetadata
            if meta.rewardKind == nil { meta.rewardKind = incMeta.rewardKind }
            if meta.amountMinorUnits == nil && meta.amountUnit == nil,
               let minor = incMeta.amountMinorUnits, let unit = incMeta.amountUnit {
                meta.amountMinorUnits = minor
                meta.amountUnit = unit
                if !target.isFieldLocked("value_display") {
                    target.valueDisplay = ScaledQuantity(minorUnits: minor, unit: unit).formattedString
                }
            }
            target.rewardMetadata = meta
        }
    }

    private static func applySingleGrant(
        _ rec: EntitlementRecord,
        in db: Database,
        now: String
    ) throws -> GrantOutcome {
        if let originKey = rec.originKey, !originKey.isEmpty {
            if var existing = try EntitlementRecord.fetchOne(db, key: rec.id)
                ?? EntitlementRecord.filter(Column("origin_key") == originKey).fetchOne(db) {
                if rec.storedCode != nil { existing = try resolved(existing, in: db) }
                switch try lateCredentialMatch(applying: rec, to: existing, in: db) {
                case .none:
                    try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
                    return .applied(existing)
                case .unique(let conflict):
                    return .ambiguous([existing, conflict].sorted { $0.id < $1.id })
                case .ambiguous(let conflicts):
                    return .ambiguous(([existing] + conflicts).sorted { $0.id < $1.id })
                }
            }
        }

        switch try matchCredentialEntitlement(for: rec, excludingId: nil, in: db) {
        case .unique(var existing):
            try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
            return .applied(existing)
        case .ambiguous(let candidates):
            return .ambiguous(candidates)
        case .none:
            if let retiredMatch = try retiredVoucherGroupHost(for: rec, in: db) {
                return .retired(retiredMatch)
            }
            let inserted = rec
            try inserted.insert(db)
            return .applied(inserted)
        }
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func mergeGrantedEntitlement(
        _ existing: inout EntitlementRecord,
        from incoming: EntitlementRecord,
        in db: Database,
        now: String
    ) throws {
        let previousParticipationId = nonEmpty(existing.linkedParticipationId)
        existing.ledger = LocalMerge.mergeEntitlementLogs(existing.ledger, incoming.ledger)
        if !existing.isFieldLocked("state") || !incoming.ledger.isEmpty {
            existing.reconcileVoucherState()
        }
        if existing.family == .pointsMilesAccount {
            Self.reconcileAirlineCalibrationMetadata(&existing)
        }
        existing.attachments = LocalMerge.mergeAttachments(existing.attachments, incoming.attachments)
        existing.sourceIds = Array(Set(existing.sourceIds + incoming.sourceIds)).sorted()
        var pendingGroupEvidence: RewardMetadata.VoucherGroup?
        if let view = existing.voucherView, let code = incoming.storedCode {
            guard view.code == code else { throw WriteConflict.stale("credential") }
            if let expiry = incoming.storedExpiry {
                pendingGroupEvidence = RewardMetadata.VoucherGroup(
                    members: view.members,
                    codes: [code],
                    expiriesByCode: [code: [expiry]]
                )
            }
        } else if !existing.isFieldLocked("expires_at"), existing.storedExpiry == nil {
            existing.storedExpiry = incoming.storedExpiry
        }
        if !existing.isFieldLocked("expected_payout_deadline"), existing.expectedPayoutDeadline == nil {
            existing.expectedPayoutDeadline = incoming.expectedPayoutDeadline
        }
        if existing.voucherView == nil, !existing.isFieldLocked("credential_code"), existing.storedCode == nil {
            existing.storedCode = incoming.storedCode
        }
        fillMissingScopeFields(&existing, from: incoming)
        if existing.family != .pointsMilesAccount {
            var meta = existing.rewardMetadata
            let incMeta = incoming.rewardMetadata
            if meta.estimatedPayoutDate == nil { meta.estimatedPayoutDate = incMeta.estimatedPayoutDate }
            if let incBy = incMeta.fulfilledByIds, !incBy.isEmpty {
                meta.fulfilledByIds = Array(Set((meta.fulfilledByIds ?? []) + incBy)).sorted()
            }
            if let incFor = incMeta.fulfillsIds, !incFor.isEmpty {
                meta.fulfillsIds = Array(Set((meta.fulfillsIds ?? []) + incFor)).sorted()
            }
            existing.rewardMetadata = meta
        }
        try existing.update(db)
        if let pendingGroupEvidence {
            try supplementVoucherGroup(pendingGroupEvidence, in: db, now: now)
            if let refreshed = try EntitlementRecord.fetchOne(db, key: existing.id) {
                existing = try Self.resolved(refreshed, in: db)
            }
        }
        if previousParticipationId != nonEmpty(existing.linkedParticipationId) {
            try ReceiptFact.refreshParticipation(for: existing, in: db)
        }
    }

    /// Resolves compatible credential-code voucher candidates using the unique strict evidence-superset rule.
    /// Incomparable candidates (e.g., one matches only holding or offer while another matches only period)
    /// return `.ambiguous` for review instead of ranking by field order.
    static func matchCredentialEntitlement(
        for raw: EntitlementRecord,
        excludingId: String? = nil,
        in db: Database
    ) throws -> CredentialMatch {
        var incoming = raw
        incoming.canonicalIssuer = IssuerRegistry.canonicalName(for: incoming.issuer)
        incoming.credentialCode = nonEmpty(incoming.credentialCode)
        incoming.periodKey = nonEmpty(incoming.periodKey)

        let allowedState = excludingId == nil
            ? incoming.state == .available
            : (incoming.state == .available || incoming.state == .used)
        guard incoming.family == .voucherInstance,
              !incoming.isCashCredit,
              allowedState,
              let code = incoming.credentialCode else {
            return .none
        }

        let incomingHoldings = try effectiveHoldings(for: incoming, in: db)
        let incomingMeta = incoming.rewardMetadata
        let incomingAmount = structuredAmount(incomingMeta)
        let incomingOffer = nonEmpty(incoming.linkedOfferId)
        let incomingPeriod = nonEmpty(incoming.periodKey)
        let incomingPart = nonEmpty(incoming.linkedParticipationId)

        // Split credential lookup into two indexed paths:
        // 1) Point lookup via `idx_entitlements_credential(family, canonical_issuer, credential_code)`
        // 2) Voucher-group assignment lookup via `idx_entitlements_voucher_group` partial index
        let directMatches = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements
            WHERE family = ? AND canonical_issuer = ? AND credential_code = ?
            """, arguments: [WalletFamily.voucherInstance.rawValue, incoming.canonicalIssuer, code])

        let assignedIDs = try String.fetchAll(db, sql: """
            SELECT DISTINCT a.key
            FROM entitlements AS owner, json_each(owner.metadata_json, '$.voucherGroup.assignments') AS a
            WHERE owner.deleted_at IS NULL
              AND owner.family = ?
              AND owner.canonical_issuer = ?
              AND instr(owner.metadata_json, '"voucherGroup"') > 0
              AND a.value = ?
            """, arguments: [WalletFamily.voucherInstance.rawValue, incoming.canonicalIssuer, code])

        var matchesByID = Dictionary(uniqueKeysWithValues: directMatches.map { ($0.id, $0) })
        let missingAssignedIDs = assignedIDs.filter { matchesByID[$0] == nil }
        if !missingAssignedIDs.isEmpty {
            let assignedRows = try EntitlementRecord.filter(keys: missingAssignedIDs).fetchAll(db)
            for row in assignedRows where row.family == .voucherInstance && row.canonicalIssuer == incoming.canonicalIssuer {
                matchesByID[row.id] = row
            }
        }
        let matches = Array(matchesByID.values)

        // Batch-fetch participations and voucher-group sibling batches to avoid N+1 queries inside `.compactMap`.
        let neededParticipationIDs = Array(Set(matches.compactMap { nonEmpty($0.linkedParticipationId) }))
        let subjectHoldingByParticipationID: [String: String] = {
            guard !neededParticipationIDs.isEmpty,
                  let rows = try? ParticipationRecord.filter(keys: neededParticipationIDs).fetchAll(db) else {
                return [:]
            }
            var map: [String: String] = [:]
            for row in rows {
                if let subject = nonEmpty(row.subjectHoldingId) {
                    map[row.id] = subject
                }
            }
            return map
        }()

        let neededBatchIDs = Array(Set(matches.compactMap { cand -> String? in
            guard cand.deletedAt == nil, cand.storedCode == nil, cand.rewardMetadata.voucherGroup != nil else { return nil }
            return nonEmpty(cand.issuanceBatchId)
        }))
        let resolvedByID: [String: EntitlementRecord] = {
            guard !neededBatchIDs.isEmpty,
                  let siblings = try? EntitlementRecord
                    .filter(neededBatchIDs.contains(Column("issuance_batch_id")) && Column("deleted_at") == nil)
                    .fetchAll(db) else {
                return [:]
            }
            let projected = projectVoucherGroups(siblings)
            return Dictionary(uniqueKeysWithValues: projected.map { ($0.id, $0) })
        }()

        let candidates: [(record: EntitlementRecord, evidence: CredentialEvidence)] = matches
            .compactMap { cand in
                if let excludingId, cand.id == excludingId { return nil }
                guard !cand.isCashCredit,
                      scopeCompatible(cand.linkedOfferId, incomingOffer),
                      scopeCompatible(cand.periodKey, incomingPeriod),
                      scopeCompatible(cand.linkedParticipationId, incomingPart) else {
                    return nil
                }
                let candHoldings = Self.effectiveHoldings(for: cand, subjectHoldingByParticipationID: subjectHoldingByParticipationID)
                guard holdingsCompatible(candHoldings, incomingHoldings) else { return nil }
                // Never swallow a card-scoped available voucher into an unscoped non-available (e.g. used) voucher.
                if (cand.state != .available && candHoldings.isEmpty && !incomingHoldings.isEmpty)
                    || (incoming.state != .available && incomingHoldings.isEmpty && !candHoldings.isEmpty) {
                    return nil
                }
                let candMeta = cand.rewardMetadata
                if let lhsKind = candMeta.rewardKind, let rhsKind = incomingMeta.rewardKind, lhsKind != rhsKind {
                    return nil
                }
                let candAmount = structuredAmount(candMeta)
                if let lhsAmount = candAmount, let rhsAmount = incomingAmount, lhsAmount != rhsAmount {
                    return nil
                }
                var evidence: CredentialEvidence = []
                if !incomingHoldings.isEmpty && !candHoldings.isEmpty { evidence.insert(.holding) }
                if incomingPart != nil && nonEmpty(cand.linkedParticipationId) != nil { evidence.insert(.participation) }
                if incomingOffer != nil && nonEmpty(cand.linkedOfferId) != nil { evidence.insert(.offer) }
                if incomingPeriod != nil && nonEmpty(cand.periodKey) != nil { evidence.insert(.period) }
                if incomingAmount != nil && candAmount != nil { evidence.insert(.amount) }
                let candidate = resolvedByID[cand.id] ?? cand
                guard candidate.credentialCode == code else { return nil }
                return (candidate, evidence)
            }

        let active = candidates.filter { $0.record.deletedAt == nil }
        let pool = active.isEmpty ? candidates : active
        guard !pool.isEmpty else { return .none }
        if pool.count == 1 { return .unique(pool[0].record) }

        // Select a candidate only when its matched evidence is a strict superset of every other candidate's.
        let maximal = pool.filter { cand in
            !pool.contains { other in other.evidence.isStrictSuperset(of: cand.evidence) }
        }
        if maximal.count == 1 {
            return .unique(maximal[0].record)
        }
        return .ambiguous(maximal.map(\.record).sorted { $0.id < $1.id })
    }

    static func scopeCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = nonEmpty(lhs), let rhs = nonEmpty(rhs) else { return true }
        return lhs == rhs
    }

    private static func effectiveHoldings(
        for record: EntitlementRecord,
        subjectHoldingByParticipationID: [String: String]
    ) -> Set<String> {
        let direct = Set(record.linkedHoldingIds.compactMap(nonEmpty))
        if !direct.isEmpty { return direct }
        if let pid = nonEmpty(record.linkedParticipationId),
           let subject = subjectHoldingByParticipationID[pid] {
            return [subject]
        }
        return Set(record.unlinkedHoldingIds.compactMap(nonEmpty))
    }

    static func effectiveHoldings(for record: EntitlementRecord, in db: Database) throws -> Set<String> {
        let direct = Set(record.linkedHoldingIds.compactMap(nonEmpty))
        if !direct.isEmpty { return direct }
        if let pid = nonEmpty(record.linkedParticipationId),
           let subject = try ParticipationRecord.fetchOne(db, key: pid)?.subjectHoldingId,
           let normalized = nonEmpty(subject) {
            return [normalized]
        }
        // Preserve historical issuance holding scope after a holding is unlinked or deleted.
        return Set(record.unlinkedHoldingIds.compactMap(nonEmpty))
    }

    static func holdingsCompatible(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return true }
        return !lhs.isDisjoint(with: rhs)
    }

    struct RewardReconcileScope: Hashable {
        let offerId: String
        let periodKey: String
    }

    /// Detaches counterparties' `fulfillsIds` / `fulfilledByIds` references to `records` and returns
    /// every affected `(offerId, periodKey)` scope so `reconcileRewards` can reopen auto-closed rights.
    static func detachRewardLinks(
        for records: [EntitlementRecord],
        in db: Database
    ) throws -> Set<RewardReconcileScope> {
        let removedIDs = Set(records.map(\.id))
        guard !removedIDs.isEmpty else { return [] }

        var scopes = Set<RewardReconcileScope>()
        var counterpartyIDs = Set<String>()
        for rec in records {
            if let offer = nonEmpty(rec.linkedOfferId), let period = nonEmpty(rec.periodKey) {
                scopes.insert(RewardReconcileScope(offerId: offer, periodKey: period))
            }
            guard rec.family != .pointsMilesAccount else { continue }
            let meta = rec.rewardMetadata
            for id in (meta.fulfillsIds ?? []) where !removedIDs.contains(id) {
                counterpartyIDs.insert(id)
            }
            for id in (meta.fulfilledByIds ?? []) where !removedIDs.contains(id) {
                counterpartyIDs.insert(id)
            }
        }

        if !counterpartyIDs.isEmpty {
            let counterparties = try EntitlementRecord.filter(keys: Array(counterpartyIDs)).fetchAll(db)
            for var other in counterparties {
                if let offer = nonEmpty(other.linkedOfferId), let period = nonEmpty(other.periodKey) {
                    scopes.insert(RewardReconcileScope(offerId: offer, periodKey: period))
                }
                guard other.family != .pointsMilesAccount else { continue }
                var meta = other.rewardMetadata
                let oldMeta = meta
                if let by = meta.fulfilledByIds {
                    let filtered = by.filter { !removedIDs.contains($0) }
                    meta.fulfilledByIds = filtered.isEmpty ? nil : filtered
                }
                if let forIds = meta.fulfillsIds {
                    let filtered = forIds.filter { !removedIDs.contains($0) }
                    meta.fulfillsIds = filtered.isEmpty ? nil : filtered
                }
                if meta != oldMeta {
                    other.rewardMetadata = meta
                    try other.update(db)
                }
            }
        }
        return scopes
    }

    /// Clears `fulfillsIds` / `fulfilledByIds` on `rec` itself (and reopens an unlocked auto-closed state).
    static func clearRewardLinks(on rec: inout EntitlementRecord) {
        guard rec.family != .pointsMilesAccount else { return }
        var meta = rec.rewardMetadata
        let oldMeta = meta
        let oldState = rec.state
        meta.fulfillsIds = nil
        meta.fulfilledByIds = nil
        if rec.state == .fulfilled, !rec.isFieldLocked("state"), let original = meta.fulfilledFrom {
            rec.state = original
            meta.fulfilledFrom = nil
        }
        if meta != oldMeta || rec.state != oldState {
            rec.rewardMetadata = meta
        }
    }

    /// Prunes any `fulfillsIds` / `fulfilledByIds` on `rec` pointing to missing or trashed rows.
    static func pruneStaleRewardLinks(on rec: inout EntitlementRecord, in db: Database) throws {
        guard rec.family != .pointsMilesAccount else { return }
        var meta = rec.rewardMetadata
        let referenced = Set((meta.fulfillsIds ?? []) + (meta.fulfilledByIds ?? []))
        guard !referenced.isEmpty else { return }
        let activeIDs = Set(
            try EntitlementRecord.filter(keys: Array(referenced))
                .filter(Column("deleted_at") == nil)
                .fetchAll(db)
                .map(\.id)
        )
        let oldMeta = meta
        let oldState = rec.state
        if let by = meta.fulfilledByIds {
            let kept = by.filter { activeIDs.contains($0) }
            meta.fulfilledByIds = kept.isEmpty ? nil : kept
        }
        if let forIds = meta.fulfillsIds {
            let kept = forIds.filter { activeIDs.contains($0) }
            meta.fulfillsIds = kept.isEmpty ? nil : kept
        }
        if rec.state == .fulfilled, !rec.isFieldLocked("state"),
           (meta.fulfilledByIds ?? []).isEmpty, let original = meta.fulfilledFrom {
            rec.state = original
            meta.fulfilledFrom = nil
        }
        if meta != oldMeta || rec.state != oldState {
            rec.rewardMetadata = meta
        }
    }

    private static func structuredAmount(_ meta: RewardMetadata) -> ScaledQuantity? {
        guard let minor = meta.amountMinorUnits, minor >= 0, let unit = meta.amountUnit else { return nil }
        return ScaledQuantity(minorUnits: minor, unit: unit)
    }

    /// Rebind earlier unlinked grants in `(offerId, periodKey)` when a unique compatible
    /// participation exists, then re-evaluate reward lifecycle closure for that scope.
    internal static func reconcileRewards(
        offerId: String, periodKey: String, now: String, in db: Database
    ) throws {
        _ = try reconcileRewardScope(offerId: offerId, periodKey: periodKey, now: now, in: db)
    }

    /// Re-evaluate only the affected campaign periods. An automatic closure is reversible;
    /// personal decisions and links outside the scope are not. Never infer a stage from an ID.
    private static func reconcileRewardLifecycle(
        for persisted: inout [EntitlementRecord], in db: Database, now: String
    ) throws {
        struct Scope: Hashable { let offer: String; let period: String }
        let scopes = Set(persisted.compactMap { row -> Scope? in
            guard row.deletedAt == nil, row.family == .voucherInstance || row.family == .recurringClaimRight,
                  let offer = nonEmpty(row.linkedOfferId), let period = nonEmpty(row.periodKey) else { return nil }
            return Scope(offer: offer, period: period)
        })
        var changed: [String: EntitlementRecord] = [:]
        for scope in scopes {
            let updated = try reconcileRewardScope(offerId: scope.offer, periodKey: scope.period, now: now, in: db)
            for (id, row) in updated { changed[id] = row }
        }
        for i in persisted.indices {
            if let row = changed[persisted[i].id] { persisted[i] = row }
        }
    }

    private static func reconcileRewardScope(
        offerId: String, periodKey: String, now: String, in db: Database
    ) throws -> [String: EntitlementRecord] {
        guard let offer = nonEmpty(offerId), let period = nonEmpty(periodKey) else { return [:] }
        var rows = try EntitlementRecord.filter(
            Column("deleted_at") == nil && Column("linked_offer_id") == offer
                && Column("period_key") == period
                && [WalletFamily.voucherInstance.rawValue, WalletFamily.recurringClaimRight.rawValue].contains(Column("family"))
        ).fetchAll(db)
        guard !rows.isEmpty else { return [:] }

        let participations = try ParticipationRecord
            .filter(Column("offer_id") == offer && Column("period_key") == period)
            .fetchAll(db)
        var reboundIds = Set<String>()
        if !participations.isEmpty {
            let existingParticipationIds = Set(rows.compactMap { nonEmpty($0.linkedParticipationId) })
            let existingRowHoldings = Set(rows.flatMap {
                ($0.linkedHoldingIds + $0.unlinkedHoldingIds).compactMap(nonEmpty)
            })
            for i in rows.indices where nonEmpty(rows[i].linkedParticipationId) == nil {
                let rowHoldings = Set(rows[i].linkedHoldingIds.compactMap(nonEmpty))
                let target: ParticipationRecord?
                if !rowHoldings.isEmpty {
                    guard rowHoldings.count == 1, let card = rowHoldings.first else { continue }
                    let matches = participations.filter { nonEmpty($0.subjectHoldingId) == card }
                    target = matches.count == 1 ? matches[0] : nil
                } else if participations.count == 1, let sole = participations.first {
                    guard rows[i].unlinkedHoldingIds.isEmpty,
                          existingParticipationIds.allSatisfy({ $0 == sole.id }) else { continue }
                    if let subject = nonEmpty(sole.subjectHoldingId) {
                        guard existingRowHoldings.allSatisfy({ $0 == subject }) else {
                            continue
                        }
                    }
                    target = sole
                } else {
                    target = nil
                }
                guard let target else { continue }
                rows[i].linkedParticipationId = target.id
                if rowHoldings.isEmpty, let subject = nonEmpty(target.subjectHoldingId),
                   !rows[i].unlinkedHoldingIds.contains(subject) {
                    rows[i].linkedHoldingIds = [subject]
                }
                reboundIds.insert(rows[i].id)
            }
        }

        var metadata: [String: RewardMetadata] = [:]
        let evidence = rows.map { row in
            let meta = row.rewardMetadata
            metadata[row.id] = meta
            return Reward(row, metadata: meta)
        }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
        let adjustable = Set(evidence.filter { item in
            item.canClose && (metadata[item.id]?.fulfilledByIds ?? []).allSatisfy { metadata[$0] != nil }
        }.map(\.id))

        var closedBy: [String: [String]] = [:]
        var fulfills: [String: [String]] = [:]
        if !adjustable.isEmpty {
            let distinctParticipations = Set(evidence.compactMap(\.batch.participation) + participations.map(\.id))
            let distinctHoldings = Set(
                evidence.flatMap { $0.batch.holdings.union($0.batch.unlinkedHoldings) }
                    + participations.compactMap { nonEmpty($0.subjectHoldingId) }
            )
            var reserved = Set<String>()
            for (id, meta) in metadata {
                if !adjustable.contains(id) { reserved.formUnion(meta.fulfilledByIds ?? []) }
                let fixed = (meta.fulfillsIds ?? []).filter { !adjustable.contains($0) }
                if !fixed.isEmpty { fulfills[id] = fixed }
            }

            // A promise may fulfill a claim and itself be fulfilled by a delivery. A delivery
            // consumed by a promise cannot also settle a second, unrelated claim.
            func allocate(from stage: EntitlementState, to prior: EntitlementState) {
                let rights = evidence.filter { $0.stage == prior && adjustable.contains($0.id) && closedBy[$0.id] == nil }
                guard !rights.isEmpty else { return }
                let available = evidence.filter { $0.stage == stage && fulfills[$0.id] == nil && !reserved.contains($0.id) }
                let batches = Dictionary(grouping: available, by: \.batch).values.sorted {
                    ($0[0].time, $0[0].id) < ($1[0].time, $1[0].id)
                }
                // Prefer exact participation/holding scope before considering an earlier, unscoped receipt.
                for fallback in [false, true] {
                    for batch in batches {
                        let items = batch.filter { fulfills[$0.id] == nil }
                        guard let first = items.first,
                              !fallback || first.batch.participation != nil || !first.batch.holdings.isEmpty else { continue }
                        let candidates = rights.filter { right in
                            guard closedBy[right.id] == nil, first.canFulfill(right) else { return false }
                            if !fallback {
                                if first.batch.participation != nil || right.batch.participation != nil {
                                    return first.batch.participation == right.batch.participation
                                }
                                // Both have nil participation: require identical holding scope so a card-scoped
                                // delivery never bypasses multi-card protection via `nil == nil`.
                                return first.batch.holdings == right.batch.holdings
                            }
                            guard right.batch.participation == nil else { return false }
                            if right.batch.holdings.isEmpty {
                                guard distinctParticipations.count <= 1 else { return false }
                                if !first.batch.holdings.isEmpty,
                                   !distinctHoldings.isSubset(of: first.batch.holdings) {
                                    return false
                                }
                            } else if first.batch.participation == nil {
                                return false
                            }
                            return !available.contains { other in
                                let otherScoped = other.batch.participation != nil || !other.batch.holdings.isEmpty
                                let differentScope = other.batch.participation != first.batch.participation
                                    || other.batch.holdings != first.batch.holdings
                                return otherScoped && differentScope
                                    && fulfills[other.id] == nil && other.canFulfill(right)
                            }
                        }
                        for (right, deliveries) in Reward.match(items, to: candidates) {
                            closedBy[right.id] = deliveries.map(\.id).sorted()
                            for item in deliveries { fulfills[item.id] = [right.id] }
                        }
                    }
                }
            }
            allocate(from: .promised, to: .claimable)
            allocate(from: .available, to: .promised)
            allocate(from: .available, to: .claimable)
        }

        var changed: [String: EntitlementRecord] = [:]
        for var row in rows {
            let rebound = reboundIds.contains(row.id)
            var stateOrMetaChanged = false
            if !adjustable.isEmpty, var meta = metadata[row.id] {
                let oldState = row.state
                if adjustable.contains(row.id) {
                    let original = meta.fulfilledFrom ?? row.state
                    meta.fulfilledByIds = closedBy[row.id]
                    meta.fulfilledFrom = closedBy[row.id] == nil ? nil : original
                    row.state = meta.fulfilledFrom == nil ? original : .fulfilled
                }
                meta.fulfillsIds = fulfills[row.id]
                if row.state != oldState || meta != metadata[row.id] {
                    row.rewardMetadata = meta
                    stateOrMetaChanged = true
                }
            }
            guard rebound || stateOrMetaChanged else { continue }
            try row.update(db)
            if rebound {
                try ReceiptFact.refreshParticipation(for: row, in: db)
            }
            changed[row.id] = row
        }
        return changed
    }

    /// Small, decoded view of the evidence needed to match rewards without parsing display amounts.
    private struct Reward {
        struct Batch: Hashable {
            let id: String
            let participation: String?
            let holdings: Set<String>
            let unlinkedHoldings: Set<String>
            let kind: RewardKind?
        }
        struct Tier: Equatable {
            let batch: Batch
            let amount: ScaledQuantity?
            let title: String
            let valueDisplay: String
            let expiresAt: String?
            let expectedPayoutDeadline: String?
        }
        let id: String
        let time: String
        let batch: Batch
        let tier: Tier
        let stage: EntitlementState
        let amount: ScaledQuantity?
        let canClose: Bool

        init(_ row: EntitlementRecord, metadata: RewardMetadata) {
            id = row.id
            time = FieldClock.key(row.createdAt)
            let isNegativeCashCreditReversal: Bool = {
                guard row.state == .credited else { return false }
                if let minor = metadata.amountMinorUnits {
                    return minor < 0
                }
                let trimmedValue = row.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedTitle = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmedValue.hasPrefix("-") || trimmedTitle.hasPrefix("冲回")
            }()
            let isDeliveredVoucher = row.family == .voucherInstance
                && (row.state == .available || row.state == .used || row.state == .expired)
            let kind: RewardKind? = if row.state == .credited {
                .cashCredit
            } else if let explicit = metadata.rewardKind {
                explicit
            } else if row.credentialCode != nil || isDeliveredVoucher {
                .voucher
            } else {
                nil
            }
            let batch = Batch(
                id: nonEmpty(row.issuanceBatchId) ?? row.id,
                participation: nonEmpty(row.linkedParticipationId),
                holdings: Set(row.linkedHoldingIds.compactMap(nonEmpty)),
                unlinkedHoldings: Set(row.unlinkedHoldingIds.compactMap(nonEmpty)),
                kind: kind
            )
            self.batch = batch
            switch row.state {
            case .used:
                stage = .available // Delivered, not necessarily redeemable.
            case .credited:
                // Negative cash-credit reversals/clawbacks are never positive deliveries.
                stage = isNegativeCashCreditReversal ? .credited : .available
            case .expired:
                // An expired voucher instance was still delivered and must not reopen its claimable right.
                stage = row.family == .voucherInstance ? .available : .expired
            case .fulfilled:
                stage = metadata.fulfilledFrom ?? .fulfilled
            default:
                stage = row.state
            }
            canClose = (stage == .promised || stage == .claimable) && !row.isFieldLocked("state")
            let amount = WalletRepository.structuredAmount(metadata)
            self.amount = amount
            self.tier = Tier(
                batch: batch,
                amount: amount,
                title: nonEmpty(row.title) ?? "",
                valueDisplay: nonEmpty(row.valueDisplay) ?? "",
                expiresAt: nonEmpty(row.expiresAt),
                expectedPayoutDeadline: nonEmpty(row.expectedPayoutDeadline)
            )
        }

        func canFulfill(_ right: Reward) -> Bool {
            guard time >= right.time,
                  batch.kind == nil || right.batch.kind == nil || batch.kind == right.batch.kind else {
                return false
            }
            if !batch.unlinkedHoldings.isEmpty && !batch.unlinkedHoldings.isDisjoint(with: right.batch.holdings) {
                return false
            }
            if !right.batch.unlinkedHoldings.isEmpty && !right.batch.unlinkedHoldings.isDisjoint(with: batch.holdings) {
                return false
            }
            if batch.holdings.isEmpty && !batch.unlinkedHoldings.isEmpty {
                return right.batch.holdings.isEmpty
                    && batch.participation != nil
                    && batch.participation == right.batch.participation
                    && !batch.unlinkedHoldings.isDisjoint(with: right.batch.unlinkedHoldings)
            }
            if right.batch.holdings.isEmpty && !right.batch.unlinkedHoldings.isEmpty {
                return false
            }
            return right.batch.holdings.isEmpty || !batch.holdings.isDisjoint(with: right.batch.holdings)
        }

        static func match(_ items: [Reward], to rights: [Reward]) -> [(Reward, [Reward])] {
            guard !rights.isEmpty else { return [] }
            // Only interchangeable slots of the same issuance and tier may be allocated arbitrarily.
            func unique(_ candidates: [Reward]) -> Reward? {
                guard let first = candidates.first, candidates.allSatisfy({ $0.tier == first.tier }) else { return nil }
                return first
            }
            // A split award can settle ONE right, only when there is no competing per-item match.
            if items.count > 1, let unit = items.first?.amount?.unit {
                var total: Int64 = 0
                var comparable = true
                for item in items {
                    guard let value = item.amount, value.unit == unit,
                          value.minorUnits <= Int64.max - total else { comparable = false; break }
                    total += value.minorUnits
                }
                if comparable {
                    let split = rights.filter { $0.amount == ScaledQuantity(minorUnits: total, unit: unit) }
                    if !split.isEmpty {
                        guard let right = unique(split), !rights.contains(where: { candidate in
                            items.contains { $0.amount == candidate.amount }
                        }) else { return [] }
                        return [(right, items)]
                    }
                }
            }
            var remaining = rights
            var matches: [(Reward, [Reward])] = []
            for item in items.filter({ $0.amount != nil }) + items.filter({ $0.amount == nil }) {
                let exact = remaining.filter { $0.amount == item.amount }
                let pool = item.amount == nil || remaining.allSatisfy({ $0.amount == nil }) ? remaining : exact
                guard let right = unique(pool) else { continue }
                matches.append((right, [item]))
                remaining.removeAll { $0.id == right.id }
            }
            return matches
        }
    }
}
