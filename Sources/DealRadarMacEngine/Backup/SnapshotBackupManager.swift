import DealRadarCore
import Foundation
import GRDB

public struct BackupSnapshotInfo: Equatable, Hashable, Sendable {
    public let url: URL
    public let filename: String
    public let createdAt: Date
    public let byteSize: Int64
    public let isSafetySnapshot: Bool

    public init(url: URL, filename: String, createdAt: Date, byteSize: Int64, isSafetySnapshot: Bool) {
        self.url = url
        self.filename = filename
        self.createdAt = createdAt
        self.byteSize = byteSize
        self.isSafetySnapshot = isSafetySnapshot
    }
}

public enum SnapshotBackupError: Error, Equatable, Sendable {
    case backupFileNotFound(String)
    case invalidSnapshotSchema(String)
}

/// Lean Mac-only local SQLite snapshot backup manager (F1–F4):
/// - Daily automatic GRDB WAL-safe `dbPool.backup(to:)` keeping the latest **7 rolling local snapshots**.
/// - Manual backup export & **full-replace restore** (always taking an automatic pre-restore safety snapshot first,
///   stripping stale `ck_system_fields` and marking restored rows `sync_dirty = 1` so CloudKit resets `RewardsFilterZone` cleanly).
public final class SnapshotBackupManager: Sendable {
    public static let automaticRetentionCount = 7
    private static let autoPrefix = "library-"
    private static let safetyPrefix = "safety-pre-restore-"

    public let backupDirectoryURL: URL

    public init(libraryRoot: URL) throws {
        let dir = libraryRoot.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.backupDirectoryURL = dir
    }

    /// Takes an online WAL-safe SQLite snapshot and rotates automatic backups to retain the latest 7 copies.
    @discardableResult
    public func createAutomaticSnapshot(
        from container: DatabaseContainer,
        now: Date = Date()
    ) throws -> BackupSnapshotInfo {
        let filename = "\(Self.autoPrefix)\(timestampSlug(now)).sqlite"
        let destURL = uniqueDestinationURL(filename: filename)
        try container.backup(to: destURL)
        try pruneAutomaticSnapshots(keepLatest: Self.automaticRetentionCount)
        return try snapshotInfo(at: destURL)
    }

    /// Exports a manual backup snapshot to any user-chosen destination URL (never auto-pruned).
    @discardableResult
    public func exportManualBackup(
        from container: DatabaseContainer,
        to destinationURL: URL
    ) throws -> BackupSnapshotInfo {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try container.backup(to: destinationURL)
        return try snapshotInfo(at: destinationURL)
    }

    /// Lists local automatic and pre-restore safety snapshots (newest first) with filename, timestamp, and file size.
    public func listSnapshots() throws -> [BackupSnapshotInfo] {
        let files = try FileManager.default.contentsOfDirectory(
            at: backupDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        return try files
            .filter { $0.pathExtension.lowercased() == "sqlite" }
            .map { try snapshotInfo(at: $0) }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.filename > $1.filename
            }
    }

    /// Validates `snapshotURL`, takes an automatic pre-restore safety copy of `liveDatabaseURL` (if present),
    /// prepares the restored SQLite file (clearing `ck_system_fields` & `ck_sync_engine_state` and setting `sync_dirty = 1`),
    /// and atomically replaces `liveDatabaseURL` (clearing stale `-wal`/`-shm` sidecars).
    /// Returns the URL of the pre-restore safety snapshot (if an existing live DB was backed up).
    @discardableResult
    public func restoreFullReplace(
        from snapshotURL: URL,
        to liveDatabaseURL: URL,
        liveContainer: DatabaseContainer? = nil,
        now: Date = Date()
    ) throws -> BackupSnapshotInfo? {
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
            throw SnapshotBackupError.backupFileNotFound(snapshotURL.path)
        }
        try validateSnapshotSchema(at: snapshotURL)

        // 1. Automatic pre-restore safety snapshot
        var safetyInfo: BackupSnapshotInfo?
        if let liveContainer {
            let safetyURL = uniqueDestinationURL(filename: "\(Self.safetyPrefix)\(timestampSlug(now)).sqlite")
            try liveContainer.backup(to: safetyURL)
            safetyInfo = try snapshotInfo(at: safetyURL)
        } else if FileManager.default.fileExists(atPath: liveDatabaseURL.path) {
            let safetyURL = uniqueDestinationURL(filename: "\(Self.safetyPrefix)\(timestampSlug(now)).sqlite")
            try FileManager.default.copyItem(at: liveDatabaseURL, to: safetyURL)
            safetyInfo = try snapshotInfo(at: safetyURL)
        }

        // 2. Stage copy & reset sync metadata inside the restored DB so next launch resets RewardsFilterZone cleanly
        let liveDir = liveDatabaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        let stagedURL = liveDir.appendingPathComponent(".restore-stage-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: snapshotURL, to: stagedURL)
        do {
            let stagedQueue = try DatabaseQueue(path: stagedURL.path)
            try stagedQueue.write { db in
                for table in ["offers", "holdings", "participations", "entitlements", "user_profile"] {
                    try db.execute(sql: "UPDATE \(table) SET ck_system_fields = NULL, sync_dirty = 1, local_revision = local_revision + 1")
                }
                try db.execute(
                    sql: "DELETE FROM local_kv WHERE key IN (?, ?)",
                    arguments: [LocalKVKey.ckSyncEngineState, LocalKVKey.pendingCKDeletes]
                )
            }
        } catch {
            try? FileManager.default.removeItem(at: stagedURL)
            throw error
        }

        // 3. Remove stale WAL/SHM sidecars and atomically replace live DB
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: liveDatabaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: sidecar.path) {
                try? FileManager.default.removeItem(at: sidecar)
            }
        }
        if FileManager.default.fileExists(atPath: liveDatabaseURL.path) {
            _ = try FileManager.default.replaceItemAt(liveDatabaseURL, withItemAt: stagedURL)
        } else {
            try FileManager.default.moveItem(at: stagedURL, to: liveDatabaseURL)
        }
        return safetyInfo
    }

    // MARK: - Helpers

    private func validateSnapshotSchema(at url: URL) throws {
        let requiredTables: Set<String> = ["offers", "holdings", "participations", "entitlements", "user_profile", "local_kv"]
        let q = try DatabaseQueue(path: url.path)
        let existing: Set<String> = try q.read { db in
            let rows = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            return Set(rows)
        }
        let missing = requiredTables.subtracting(existing)
        if !missing.isEmpty {
            throw SnapshotBackupError.invalidSnapshotSchema("Missing tables: \(missing.sorted().joined(separator: ", "))")
        }
    }

    private func pruneAutomaticSnapshots(keepLatest count: Int) throws {
        let autos = try listSnapshots().filter { !$0.isSafetySnapshot && $0.filename.hasPrefix(Self.autoPrefix) }
        guard autos.count > count else { return }
        for old in autos.dropFirst(count) {
            try? FileManager.default.removeItem(at: old.url)
        }
    }

    private func snapshotInfo(at url: URL) throws -> BackupSnapshotInfo {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date) ?? Date()
        let name = url.lastPathComponent
        return BackupSnapshotInfo(
            url: url,
            filename: name,
            createdAt: modDate,
            byteSize: size,
            isSafetySnapshot: name.hasPrefix(Self.safetyPrefix)
        )
    }

    private func uniqueDestinationURL(filename: String) -> URL {
        var candidate = backupDirectoryURL.appendingPathComponent(filename)
        var counter = 1
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = backupDirectoryURL.appendingPathComponent("\(stem)-\(counter).\(ext)")
            counter += 1
        }
        return candidate
    }

    private func timestampSlug(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        return fmt.string(from: date)
    }
}
