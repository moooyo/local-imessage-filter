import Foundation
import GRDB
import SQLite3

/// Owns the GRDB `DatabasePool` and `AttachmentStore` for a DealRadar storage root.
///
/// On iOS, `defaultDatabaseURL()` always resolves inside the app's private
/// `Library/Application Support/DealRadar/` container — never inside the shared App Group —
/// eliminating `0xdead10cc` watchdog terminations while keeping extensions decoupled.
public final class DatabaseContainer: Sendable {
    public let databaseURL: URL
    public let attachmentsDirectoryURL: URL
    public let dbPool: DatabasePool
    public let attachments: AttachmentStore
    /// Non-nil when a pre-GRDB prototype SQLite file was archived before bootstrapping a clean DB.
    public let archivedLegacyDatabaseURL: URL?

    public init(databaseURL: URL? = nil, attachmentsDirectoryURL: URL? = nil) throws {
        let resolvedDBURL = try databaseURL ?? Self.defaultDatabaseURL()
        let parentDir = resolvedDBURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        #if os(iOS)
        try Self.applyIOSFileProtection(to: parentDir)
        #endif

        // Clean pre-release bootstrap: archive any pre-GRDB prototype SQLite file without `grdb_migrations`.
        let archivedURL = try Self.archivePreGRDBDatabaseIfNeeded(at: resolvedDBURL)

        let config = Self.makeConfiguration()
        let pool = try DatabasePool(path: resolvedDBURL.path, configuration: config)
        try SchemaMigrations.makeMigrator().migrate(pool)

        let resolvedAttachmentsURL = attachmentsDirectoryURL
            ?? parentDir.appendingPathComponent("Attachments", isDirectory: true)
        let attachmentStore = try AttachmentStore(directoryURL: resolvedAttachmentsURL, dbPool: pool)

        #if os(iOS)
        try Self.applyIOSFileProtection(to: resolvedDBURL)
        try Self.applyIOSFileProtection(to: resolvedAttachmentsURL)
        #endif

        self.databaseURL = resolvedDBURL
        self.attachmentsDirectoryURL = resolvedAttachmentsURL
        self.dbPool = pool
        self.attachments = attachmentStore
        self.archivedLegacyDatabaseURL = archivedURL
    }

    /// Canonical private storage path (`Library/Application Support/DealRadar/dealradar.sqlite`)
    /// on both macOS and iOS.
    public static func defaultDatabaseURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("DealRadar", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("dealradar.sqlite", isDirectory: false)
    }

    public static func makeConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        #if os(iOS)
        config.observesSuspensionNotifications = true
        #endif
        config.prepareDatabase { db in
            // GRDB DatabasePool manages WAL mode automatically; only apply synchronous=NORMAL on writer connections.
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            }
        }
        return config
    }

    /// Detects an existing non-empty SQLite file that predates GRDB migrations (no `grdb_migrations` table,
    /// or non-SQLite/incompatible prototype DB), moves it to `<stem>.pre-grdb.bak.sqlite`, and removes
    /// stale `-wal`/`-shm` sidecars so GRDB initializes a clean v1 normalized database.
    internal static func archivePreGRDBDatabaseIfNeeded(at dbURL: URL) throws -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbURL.path) else { return nil }
        let attrs = try? fm.attributesOfItem(atPath: dbURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize == 0 {
            return nil
        }

        if hasGRDBMigrationsTable(at: dbURL) {
            return nil
        }

        let dir = dbURL.deletingLastPathComponent()
        let stem = dbURL.deletingPathExtension().lastPathComponent
        var backupURL = dir.appendingPathComponent("\(stem).pre-grdb.bak.sqlite", isDirectory: false)
        if fm.fileExists(atPath: backupURL.path) {
            let suffix = Int(Date().timeIntervalSince1970)
            backupURL = dir.appendingPathComponent("\(stem).pre-grdb.\(suffix).bak.sqlite", isDirectory: false)
        }

        try fm.moveItem(at: dbURL, to: backupURL)
        for sidecarSuffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: dbURL.path + sidecarSuffix)
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
        return backupURL
    }

    private static func hasGRDBMigrationsTable(at dbURL: URL) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'grdb_migrations' LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    /// Posts GRDB's suspension notification (called by iOS main app on `scenePhase == .background`).
    public static func postSuspendNotification() {
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    /// Posts GRDB's resume notification (called by iOS main app on `scenePhase == .active`).
    public static func postResumeNotification() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    #if os(iOS)
    private static func applyIOSFileProtection(to url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }
    #endif
}
