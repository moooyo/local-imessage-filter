import Foundation
import GRDB

public struct TravelBenefitSnapshot: Sendable {
    public let programs: [TravelProgramRecord]
    public let lounges: [TravelLoungeEntryRecord]
    public let transfers: [TravelTransferEntryRecord]

    public init(
        programs: [TravelProgramRecord] = [],
        lounges: [TravelLoungeEntryRecord] = [],
        transfers: [TravelTransferEntryRecord] = []
    ) {
        self.programs = programs
        self.lounges = lounges
        self.transfers = transfers
    }
}

public struct TravelImportOutcome: Equatable, Sendable {
    public let program: TravelProgramRecord
    public let insertedCount: Int
    public let updatedCount: Int
    public let totalCount: Int
}

public final class TravelBenefitRepository: Sendable {
    let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
    }

    public func fetchSnapshot() throws -> TravelBenefitSnapshot {
        try db.read { db in
            let programs = try TravelProgramRecord
                .order(Column("canonical_issuer"), Column("program_name"))
                .fetchAll(db)
            let lounges = try TravelLoungeEntryRecord
                .order(Column("city"), Column("station_name"), Column("terminal"), Column("lounge_name"))
                .fetchAll(db)
            let transfers = try TravelTransferEntryRecord
                .order(Column("city"), Column("station_name"))
                .fetchAll(db)
            return TravelBenefitSnapshot(programs: programs, lounges: lounges, transfers: transfers)
        }
    }

    public func findMatchingProgram(
        kind: TravelBenefitKind,
        issuer: String,
        programName: String
    ) throws -> TravelProgramRecord? {
        let canonical = IssuerRegistry.canonicalName(for: issuer)
        let trimmedName = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        return try db.read { db in
            try TravelProgramRecord
                .filter(Column("kind") == kind.rawValue)
                .filter(Column("canonical_issuer") == canonical)
                .filter(Column("program_name") == trimmedName)
                .fetchOne(db)
        }
    }

    @discardableResult
    public func importProgram(
        program draftProgram: TravelProgramRecord,
        loungeEntries: [TravelLoungeEntryRecord] = [],
        transferEntries: [TravelTransferEntryRecord] = [],
        mode: TravelImportMode,
        preserveExistingLinksWhenEmpty: Bool = true,
        now: String = ISO8601Timestamp.string()
    ) throws -> TravelImportOutcome {
        try db.write { db in
            let existing = try TravelProgramRecord.fetchOne(db, key: draftProgram.id)
                ?? (try TravelProgramRecord
                    .filter(Column("kind") == draftProgram.kind.rawValue)
                    .filter(Column("canonical_issuer") == draftProgram.canonicalIssuer)
                    .filter(Column("program_name") == draftProgram.programName)
                    .fetchOne(db))

            var persistedProgram: TravelProgramRecord
            if var old = existing {
                old.issuer = draftProgram.issuer
                old.canonicalIssuer = IssuerRegistry.canonicalName(for: draftProgram.issuer)
                old.programName = draftProgram.programName
                if let prov = draftProgram.provider, !prov.isEmpty {
                    old.provider = prov
                } else if mode == .replaceProgram {
                    old.provider = nil
                }
                if mode == .replaceProgram {
                    old.rules = draftProgram.rules
                    if !draftProgram.linkedHoldingIds.isEmpty || !preserveExistingLinksWhenEmpty {
                        old.linkedHoldingIds = draftProgram.linkedHoldingIds
                    }
                    if !draftProgram.linkedEntitlementIds.isEmpty || !preserveExistingLinksWhenEmpty {
                        old.linkedEntitlementIds = draftProgram.linkedEntitlementIds
                    }
                } else {
                    old.rules = old.rules.merged(with: draftProgram.rules)
                    if !draftProgram.linkedHoldingIds.isEmpty {
                        old.linkedHoldingIds = Array(Set(old.linkedHoldingIds + draftProgram.linkedHoldingIds)).sorted()
                    }
                    if !draftProgram.linkedEntitlementIds.isEmpty {
                        old.linkedEntitlementIds = Array(Set(old.linkedEntitlementIds + draftProgram.linkedEntitlementIds)).sorted()
                    }
                }
                if let file = draftProgram.sourceFilename {
                    old.sourceFilename = file
                }
                if let notes = draftProgram.sourceNotes {
                    old.sourceNotes = notes
                }
                old.updatedAt = now
                try old.update(db)
                persistedProgram = old
            } else {
                var fresh = draftProgram
                fresh.canonicalIssuer = IssuerRegistry.canonicalName(for: fresh.issuer)
                fresh.createdAt = now
                fresh.updatedAt = now
                try fresh.insert(db)
                persistedProgram = fresh
            }

            let targetProgramId = persistedProgram.id
            var insertedCount = 0
            var updatedCount = 0

            switch persistedProgram.kind {
            case .lounge:
                if mode == .replaceProgram {
                    try TravelLoungeEntryRecord
                        .filter(Column("program_id") == targetProgramId)
                        .deleteAll(db)
                }
                let existingByKey: [String: TravelLoungeEntryRecord] = {
                    guard mode == .mergeIncremental else { return [:] }
                    let rows = (try? TravelLoungeEntryRecord
                        .filter(Column("program_id") == targetProgramId)
                        .fetchAll(db)) ?? []
                    return Dictionary(rows.map { ($0.dedupKey, $0) }, uniquingKeysWith: { first, _ in first })
                }()

                var seenInBatch = Set<String>()
                var seenLocationsByBaseKey: [String: Set<String>] = [:]
                for rawEntry in loungeEntries {
                    var entry = rawEntry
                    entry.programId = targetProgramId
                    entry.updatedAt = now
                    let baseKey = entry.dedupKey
                    let normLocation = entry.locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

                    if seenInBatch.contains(baseKey) {
                        guard !normLocation.isEmpty,
                              !(seenLocationsByBaseKey[baseKey]?.contains(normLocation) ?? false) else {
                            continue
                        }
                        let disambiguatedKey = "\(baseKey)|loc:\(normLocation)"
                        guard seenInBatch.insert(disambiguatedKey).inserted else { continue }
                        entry.dedupKey = disambiguatedKey
                        seenLocationsByBaseKey[baseKey, default: []].insert(normLocation)
                    } else {
                        seenInBatch.insert(baseKey)
                        if !normLocation.isEmpty {
                            seenLocationsByBaseKey[baseKey, default: []].insert(normLocation)
                        }
                    }

                    if let old = existingByKey[entry.dedupKey] {
                        let merged = old.mergedIncremental(with: entry, now: now)
                        try merged.update(db)
                        updatedCount += 1
                    } else {
                        try entry.insert(db)
                        insertedCount += 1
                    }
                }
                let total = try TravelLoungeEntryRecord
                    .filter(Column("program_id") == targetProgramId)
                    .fetchCount(db)
                return TravelImportOutcome(
                    program: persistedProgram,
                    insertedCount: insertedCount,
                    updatedCount: updatedCount,
                    totalCount: total
                )

            case .transfer:
                if mode == .replaceProgram {
                    try TravelTransferEntryRecord
                        .filter(Column("program_id") == targetProgramId)
                        .deleteAll(db)
                }
                let existingByKey: [String: TravelTransferEntryRecord] = {
                    guard mode == .mergeIncremental else { return [:] }
                    let rows = (try? TravelTransferEntryRecord
                        .filter(Column("program_id") == targetProgramId)
                        .fetchAll(db)) ?? []
                    return Dictionary(rows.map { ($0.dedupKey, $0) }, uniquingKeysWith: { first, _ in first })
                }()

                var seenInBatch = Set<String>()
                for rawEntry in transferEntries {
                    var entry = rawEntry
                    entry.programId = targetProgramId
                    entry.updatedAt = now
                    guard seenInBatch.insert(entry.dedupKey).inserted else { continue }
                    if let old = existingByKey[entry.dedupKey] {
                        let merged = old.mergedIncremental(with: entry, now: now)
                        try merged.update(db)
                        updatedCount += 1
                    } else {
                        try entry.insert(db)
                        insertedCount += 1
                    }
                }
                let total = try TravelTransferEntryRecord
                    .filter(Column("program_id") == targetProgramId)
                    .fetchCount(db)
                return TravelImportOutcome(
                    program: persistedProgram,
                    insertedCount: insertedCount,
                    updatedCount: updatedCount,
                    totalCount: total
                )
            }
        }
    }

    @discardableResult
    public func updateProgramLinks(
        programId: String,
        holdingIds: [String],
        entitlementIds: [String],
        now: String = ISO8601Timestamp.string()
    ) throws -> TravelProgramRecord {
        try db.write { db in
            guard var program = try TravelProgramRecord.fetchOne(db, key: programId) else {
                throw WriteConflict.inactive
            }
            program.linkedHoldingIds = holdingIds
            program.linkedEntitlementIds = entitlementIds
            program.updatedAt = now
            try program.update(db)
            return program
        }
    }

    public func deleteProgram(id: String) throws {
        try db.write { db in
            try TravelLoungeEntryRecord.filter(Column("program_id") == id).deleteAll(db)
            try TravelTransferEntryRecord.filter(Column("program_id") == id).deleteAll(db)
            _ = try TravelProgramRecord.deleteOne(db, key: id)
        }
    }
}
