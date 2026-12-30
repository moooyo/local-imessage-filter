import Foundation
import GRDB

public enum WalletRepositoryError: Error, Equatable, Sendable {
    case holdingNotFound(String)
    case participationNotFound(String)
    case entitlementNotFound(String)
}

/// Manages `holdings`, `participations` (deterministic UUIDv5 scope ID), `entitlements`
/// (deterministic UUIDv5 AI ID via `origin_key`), and singleton `user_profile`.
public final class WalletRepository: Sendable {
    let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
    }

    /// Consistent multi-table SQLite read snapshot for workspace views, pending actions, and notifications.
    public struct WorkspaceSnapshot: Sendable {
        public let offers: [OfferRecord]
        public let participations: [ParticipationRecord]
        public let entitlements: [EntitlementRecord]
        public let holdings: [HoldingRecord]
        public let profile: UserProfileRecord
        public let sourcesWithPendingFacts: [SourceRecord]

        public init(
            offers: [OfferRecord],
            participations: [ParticipationRecord],
            entitlements: [EntitlementRecord],
            holdings: [HoldingRecord],
            profile: UserProfileRecord,
            sourcesWithPendingFacts: [SourceRecord] = []
        ) {
            self.offers = offers
            self.participations = participations
            self.entitlements = entitlements
            self.holdings = holdings
            self.profile = profile
            self.sourcesWithPendingFacts = sourcesWithPendingFacts
        }
    }

    /// Reads all active workspace tables (and optionally pending receipt sources) inside a single
    /// consistent SQLite read transaction to avoid cross-table tearing across UI projections.
    public func fetchWorkspaceSnapshot(includePendingSources: Bool = true) throws -> WorkspaceSnapshot {
        try db.read { db in
            let offers = try OfferRecord
                .filter(Column("deleted_at") == nil)
                .order(sql: "julianday(published_at) DESC, id ASC")
                .fetchAll(db)
            let participations = try ParticipationRecord
                .order(Column("period_key").desc, Column("created_at").desc)
                .fetchAll(db)
            let rawEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc)
                .fetchAll(db)
            let entitlements = Self.sortProjectedEntitlements(Self.projectVoucherGroups(rawEntitlements))
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("canonical_institution"), Column("name"))
                .fetchAll(db)
            let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
            let pendingSources = includePendingSources
                ? try ReceiptFact.pendingSources(activeEntitlements: rawEntitlements, activeHoldings: holdings, in: db)
                : []
            return WorkspaceSnapshot(
                offers: offers,
                participations: participations,
                entitlements: entitlements,
                holdings: holdings,
                profile: profile,
                sourcesWithPendingFacts: pendingSources
            )
        }
    }

    /// Full reload snapshot combining active workspace tables, optional trash tables, and optional source stats
    /// in a single SQLite read transaction.
    public struct WorkspaceReloadSnapshot: Sendable {
        public let holdings: [HoldingRecord]
        public let userProfile: UserProfileRecord
        public let offers: [OfferRecord]
        public let participations: [ParticipationRecord]
        public let entitlements: [EntitlementRecord]
        public let pendingSources: [SourceRecord]
        public let trashedOffers: [OfferRecord]
        public let trashedEntitlements: [EntitlementRecord]
        public let sourceHealthStats: SourceHealthStats?
        public let travelPrograms: [TravelProgramRecord]
        public let travelLounges: [TravelLoungeEntryRecord]
        public let travelTransfers: [TravelTransferEntryRecord]

        public init(
            holdings: [HoldingRecord],
            userProfile: UserProfileRecord,
            offers: [OfferRecord],
            participations: [ParticipationRecord],
            entitlements: [EntitlementRecord],
            pendingSources: [SourceRecord],
            trashedOffers: [OfferRecord],
            trashedEntitlements: [EntitlementRecord],
            sourceHealthStats: SourceHealthStats?,
            travelPrograms: [TravelProgramRecord] = [],
            travelLounges: [TravelLoungeEntryRecord] = [],
            travelTransfers: [TravelTransferEntryRecord] = []
        ) {
            self.holdings = holdings
            self.userProfile = userProfile
            self.offers = offers
            self.participations = participations
            self.entitlements = entitlements
            self.pendingSources = pendingSources
            self.trashedOffers = trashedOffers
            self.trashedEntitlements = trashedEntitlements
            self.sourceHealthStats = sourceHealthStats
            self.travelPrograms = travelPrograms
            self.travelLounges = travelLounges
            self.travelTransfers = travelTransfers
        }
    }

    public func fetchWorkspaceReloadSnapshot(
        includeSourceStats: Bool,
        todayRange: (startISO: String, endISO: String)
    ) throws -> WorkspaceReloadSnapshot {
        try db.read { db in
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("canonical_institution"), Column("name"))
                .fetchAll(db)
            let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(catalogInitialized: true)
            let offers = try OfferRecord
                .filter(Column("deleted_at") == nil)
                .order(sql: "julianday(published_at) DESC, id ASC")
                .fetchAll(db)
            let participations = try ParticipationRecord
                .order(Column("period_key").desc, Column("created_at").desc)
                .fetchAll(db)
            let rawEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc)
                .fetchAll(db)
            let entitlements = Self.sortProjectedEntitlements(Self.projectVoucherGroups(rawEntitlements))
            let pendingSources = try ReceiptFact.pendingSources(activeEntitlements: rawEntitlements, activeHoldings: holdings, in: db)
            let trashedOffers = try OfferRecord
                .filter(Column("deleted_at") != nil)
                .order(sql: "julianday(deleted_at) DESC, id ASC")
                .fetchAll(db)
            let trashedEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") != nil)
                .order(Column("deleted_at").desc, Column("created_at").desc)
                .fetchAll(db)
            let stats: SourceHealthStats? = includeSourceStats
                ? try SourceRepository.fetchSourceStats(in: db, todayRange: todayRange)
                : nil
            let travelPrograms = try TravelProgramRecord
                .order(Column("canonical_issuer"), Column("program_name"))
                .fetchAll(db)
            let travelLounges = try TravelLoungeEntryRecord
                .order(Column("city"), Column("station_name"), Column("terminal"), Column("lounge_name"))
                .fetchAll(db)
            let travelTransfers = try TravelTransferEntryRecord
                .order(Column("city"), Column("station_name"))
                .fetchAll(db)
            return WorkspaceReloadSnapshot(
                holdings: holdings,
                userProfile: profile,
                offers: offers,
                participations: participations,
                entitlements: entitlements,
                pendingSources: pendingSources,
                trashedOffers: trashedOffers,
                trashedEntitlements: trashedEntitlements,
                sourceHealthStats: stats,
                travelPrograms: travelPrograms,
                travelLounges: travelLounges,
                travelTransfers: travelTransfers
            )
        }
    }

    /// Narrow notification snapshot loading only tracked participations (plus quota-bearing peers),
    /// their referenced active offers, and active/pending entitlements (plus sibling voucher group units).
    func fetchNotificationSnapshot() throws -> WorkspaceSnapshot {
        try db.read { db in
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("canonical_institution"), Column("name"))
                .fetchAll(db)
            let activeHoldingIDs = Set(holdings.map(\.id))

            let tracked = try ParticipationRecord
                .filter(Column("tracking_enabled") == true && Column("enrollment_state") != EnrollmentState.skipped.rawValue)
                .order(Column("period_key").desc, Column("created_at").desc)
                .fetchAll(db)
                .filter { part in
                    guard let hid = part.subjectHoldingId else { return true }
                    return activeHoldingIDs.contains(hid)
                }
            let trackedOfferIDs = Array(Set(tracked.map(\.offerId)))

            var participationsByID = Dictionary(uniqueKeysWithValues: tracked.map { ($0.id, $0) })
            var offers: [OfferRecord] = []
            if !trackedOfferIDs.isEmpty {
                let chunkSize = 400
                for start in stride(from: 0, to: trackedOfferIDs.count, by: chunkSize) {
                    let chunk = Array(trackedOfferIDs[start..<min(start + chunkSize, trackedOfferIDs.count)])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let offerChunk = try OfferRecord.fetchAll(
                        db,
                        sql: "SELECT * FROM offers WHERE deleted_at IS NULL AND id IN (\(placeholders))",
                        arguments: StatementArguments(chunk)
                    )
                    offers.append(contentsOf: offerChunk)
                    // Include peer participations carrying quota uses for tracked offers so QuotaIndex stays exact.
                    let quotaPeers = try ParticipationRecord.fetchAll(
                        db,
                        sql: "SELECT * FROM participations WHERE quota_use_ids_json != '[]' AND offer_id IN (\(placeholders))",
                        arguments: StatementArguments(chunk)
                    )
                    for peer in quotaPeers where participationsByID[peer.id] == nil {
                        if let hid = peer.subjectHoldingId, !activeHoldingIDs.contains(hid) {
                            continue
                        }
                        participationsByID[peer.id] = peer
                    }
                }
            }
            let participations = Array(participationsByID.values)

            // Query active/pending entitlements via `idx_entitlements_active(deleted_at, state, expires_at)`,
            // then fetch sibling voucher-group units only for the active batches via `idx_entitlements_batch`
            // (avoids scanning historical used/expired/credited rows).
            let activeEntitlements = try EntitlementRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM entitlements
                    WHERE deleted_at IS NULL
                      AND state IN ('available', 'claimable', 'promised')
                    ORDER BY expires_at IS NULL ASC, expires_at ASC, created_at DESC
                """
            )
            var rawEntitlementsByID = Dictionary(uniqueKeysWithValues: activeEntitlements.map { ($0.id, $0) })
            let activeBatches = Array(Set(activeEntitlements.compactMap { $0.issuanceBatchId }.filter { !$0.isEmpty }))
            if !activeBatches.isEmpty {
                let chunkSize = 400
                for start in stride(from: 0, to: activeBatches.count, by: chunkSize) {
                    let chunk = Array(activeBatches[start..<min(start + chunkSize, activeBatches.count)])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let siblings = try EntitlementRecord.fetchAll(
                        db,
                        sql: "SELECT * FROM entitlements WHERE deleted_at IS NULL AND issuance_batch_id IN (\(placeholders))",
                        arguments: StatementArguments(chunk)
                    )
                    for row in siblings where rawEntitlementsByID[row.id] == nil {
                        rawEntitlementsByID[row.id] = row
                    }
                }
            }
            let rawEntitlements = Array(rawEntitlementsByID.values)
            let entitlements = Self.sortProjectedEntitlements(Self.projectVoucherGroups(rawEntitlements))
            let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
            return WorkspaceSnapshot(
                offers: offers,
                participations: participations,
                entitlements: entitlements,
                holdings: holdings,
                profile: profile,
                sourcesWithPendingFacts: []
            )
        }
    }

    // MARK: - UserProfile

    public func fetchUserProfile() throws -> UserProfileRecord {
        try db.read { db in
            if let existing = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) {
                return existing
            }
            return UserProfileRecord()
        }
    }

    @discardableResult
    public func updateUserProfile(
        catalogInitialized: Bool? = nil,
        quietStartHour: Int? = nil,
        quietEndHour: Int? = nil,
        daytimeReminderHour: Int? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(updatedAt: now)

            if let v = catalogInitialized {
                profile.catalogInitialized = v
            }
            if let v = quietStartHour {
                profile.quietStartHour = max(0, min(23, v))
            }
            if let v = quietEndHour {
                profile.quietEndHour = max(0, min(23, v))
            }
            if let daytimeReminderHour {
                profile.daytimeReminderHour = max(0, min(23, daytimeReminderHour))
            }
            profile.updatedAt = now
            try profile.save(db)
            return profile
        }
    }

    public func fetchIgnoredSeries() throws -> [String] {
        try fetchUserProfile().ignoredSeriesKeys
    }

    @discardableResult
    public func ignoreSeries(
        key: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(updatedAt: now)
            guard !trimmed.isEmpty else { return profile }
            var keys = profile.ignoredSeriesKeys
            if !keys.contains(trimmed) {
                keys.append(trimmed)
                profile.ignoredSeriesKeys = keys
            }
            profile.updatedAt = now
            try profile.save(db)
            return profile
        }
    }

    @discardableResult
    public func unignoreSeries(
        key: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(updatedAt: now)
            guard !trimmed.isEmpty else { return profile }
            var keys = profile.ignoredSeriesKeys
            keys.removeAll { $0 == trimmed }
            profile.ignoredSeriesKeys = keys
            profile.updatedAt = now
            try profile.save(db)
            return profile
        }
    }

    // MARK: - Holdings

    @discardableResult
    public func saveHolding(
        _ draft: HoldingRecord, basedOn base: HoldingRecord? = nil, now: String = ISO8601Timestamp.string()
    ) throws -> HoldingRecord {
        try db.write { db in
            if var current = try HoldingRecord.fetchOne(db, key: draft.id) {
                guard let base else { throw WriteConflict.stale("holding") }
                let wasActive = current.active
                try current.applyChanges(from: draft, basedOn: base, now: now)
                current.updatedAt = now
                try current.update(db)
                if wasActive && !current.active {
                    try Self.deactivateHoldingRelationships(current.id, in: db, now: now)
                }
                return current
            }
            guard base == nil else { throw WriteConflict.inactive }
            var rec = draft
            rec.canonicalInstitution = IssuerRegistry.canonicalName(for: rec.institution)
            rec.updatedAt = now
            try rec.insert(db)
            return rec
        }
    }

    public func fetchHoldings(activeOnly: Bool = true) throws -> [HoldingRecord] {
        try db.read { db in
            var req = HoldingRecord.order(Column("canonical_institution"), Column("name"))
            if activeOnly {
                req = req.filter(Column("active") == true)
            }
            return try req.fetchAll(db)
        }
    }

    public func deleteHolding(id: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard let existing = try HoldingRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.holdingNotFound(id)
            }
            try Self.unlinkDeletedHolding(id, in: db, now: now)
            try existing.delete(db)
        }
    }

    /// Remove relationships, never the owned balance or the immutable participation scope.
    static func unlinkDeletedHolding(
        _ id: String,
        in db: Database,
        now: String
    ) throws {
        let affected = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements WHERE EXISTS (
                SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?
            )
            """, arguments: [id])
        for var item in affected {
            try persistMembership(&item, holdingId: id, linked: false, in: db, now: now)
        }
        try deactivateCardScopedParticipations(holdingId: id, in: db, now: now)
        try pruneTravelProgramHoldingLink(id, in: db, now: now)
    }

    /// Cleans up active tracking, travel program links, and allowance-pool eligibility when a holding transitions
    /// from `active = true` to `active = false`.
    static func deactivateHoldingRelationships(
        _ id: String,
        in db: Database,
        now: String
    ) throws {
        try deactivateCardScopedParticipations(holdingId: id, in: db, now: now)
        try pruneTravelProgramHoldingLink(id, in: db, now: now)
        let affectedPools = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements
            WHERE family = ?
              AND EXISTS (SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?)
            """, arguments: [WalletFamily.allowancePool.rawValue, id])
        for var pool in affectedPools {
            try persistMembership(&pool, holdingId: id, linked: false, in: db, now: now)
        }
    }

    static func deactivateCardScopedParticipations(
        holdingId: String,
        in db: Database,
        now: String
    ) throws {
        let activeParts = try ParticipationRecord
            .filter(Column("subject_holding_id") == holdingId && Column("tracking_enabled") == true)
            .fetchAll(db)
        guard !activeParts.isEmpty else { return }
        let stopDate = ISO8601Timestamp.date(from: now)
        for var part in activeParts {
            part.trackingEnabled = false
            part.trackingSource = .stopped
            part.reminderLevel = .off
            if let stopDate {
                part.clearUnexecutedPersonalReminders(after: stopDate, now: now)
            }
            part.trackingGeneration += 1
            try part.update(db)
        }
    }

    static func pruneTravelProgramHoldingLink(
        _ holdingId: String,
        in db: Database,
        now: String
    ) throws {
        let programs = try TravelProgramRecord.fetchAll(db, sql: """
            SELECT * FROM travel_programs WHERE EXISTS (
                SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?
            )
            """, arguments: [holdingId])
        for var prog in programs {
            prog.linkedHoldingIds = prog.linkedHoldingIds.filter { $0 != holdingId }
            prog.updatedAt = now
            try prog.update(db)
        }
    }

    static func persistMembership(
        _ item: inout EntitlementRecord,
        holdingId: String,
        linked: Bool,
        in db: Database,
        now: String
    ) throws {
        var members = Set(item.linkedHoldingIds)
        guard linked || members.contains(holdingId) else { return }
        if linked {
            members.insert(holdingId)
            item.unlinkedHoldingIds.removeAll { $0 == holdingId }
        } else {
            members.remove(holdingId)
            item.unlinkedHoldingIds.append(holdingId)
        }
        item.linkedHoldingIds = members.sorted()
        if item.family == .allowancePool {
            item.allowancePoolEligibility = .limitedToLinkedHoldings
        }
        try item.update(db)
    }
}
