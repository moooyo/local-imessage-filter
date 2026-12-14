import CoreGraphics
import CryptoKit
import Foundation
import GRDB
import ImageIO
import UniformTypeIdentifiers

public struct StoredAttachment: Hashable, Sendable {
    public let sha256: String
    public let fileExt: String
    public let byteSize: Int64
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let fileURL: URL

    public init(
        sha256: String,
        fileExt: String,
        byteSize: Int64,
        pixelWidth: Int?,
        pixelHeight: Int?,
        fileURL: URL
    ) {
        self.sha256 = sha256
        self.fileExt = fileExt
        self.byteSize = byteSize
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileURL = fileURL
    }
}

public struct AttachmentGCReport: Equatable, Hashable, Sendable {
    public let deletedRowCount: Int
    public let deletedFileCount: Int
    public let deletedOrphanFileCount: Int

    public init(deletedRowCount: Int, deletedFileCount: Int, deletedOrphanFileCount: Int) {
        self.deletedRowCount = deletedRowCount
        self.deletedFileCount = deletedFileCount
        self.deletedOrphanFileCount = deletedOrphanFileCount
    }
}

public enum AttachmentStoreError: Error, LocalizedError, Equatable {
    case invalidImageData
    case sha256Mismatch(expected: String, actual: String)
    case missingSourceFile(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidImageData:
            "Unable to decode or normalize image data."
        case .sha256Mismatch(let expected, let actual):
            "Attachment SHA-256 mismatch (expected \(expected), got \(actual))."
        case .missingSourceFile(let url):
            "Attachment source file does not exist: \(url.path)"
        }
    }
}

/// Content-addressed cross-platform attachment store backed by ImageIO normalization,
/// SHA-256 portable keys, and race-free ref-counted garbage collection.
public actor AttachmentStore {
    public nonisolated let directoryURL: URL
    private let dbPool: DatabasePool
    /// Tracks SHA-256 keys currently being written to disk / inserted into `attachments`, plus a
    /// monotonic generation counter so reentrant `runGarbageCollection` never unlinks any file
    /// that started or completed ingestion after GC began.
    private var inFlightSHAs: [String: Int] = [:]
    private var gcBarrierGeneration: UInt64 = 0
    private var touchedAtGeneration: [String: UInt64] = [:]

    public static let maxPixelDimension: Int = 1600
    public static let jpegQuality: CGFloat = 0.78
    public static let gcGraceInterval: TimeInterval = 24 * 3600

    public init(directoryURL: URL, dbPool: DatabasePool) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        self.directoryURL = directoryURL
        self.dbPool = dbPool
    }

    /// Deterministic local file path resolution for a portable SHA-256 key.
    public nonisolated func fileURL(for sha256: String, fileExt: String = "jpg") -> URL {
        let safeExt = fileExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext = safeExt.isEmpty ? "jpg" : safeExt
        return directoryURL.appendingPathComponent("\(sha256).\(ext)", isDirectory: false)
    }

    /// Normalizes raw image bytes via ImageIO (cross-platform macOS/iOS, bakes EXIF orientation,
    /// strips GPS/camera metadata, caps long edge to 1600px JPEG), computes SHA-256, writes
    /// atomically to `Attachments/<sha256>.jpg`, and upserts `attachments`.
    public func ingestImageData(_ rawData: Data, now: Date = Date()) async throws -> StoredAttachment {
        let normalized = try Self.normalizeImageData(rawData)
        return try await persistNormalizedBytes(
            normalized.data,
            fileExt: "jpg",
            pixelWidth: normalized.pixelWidth,
            pixelHeight: normalized.pixelHeight,
            now: now
        )
    }

    /// Stores already-normalized image bytes (e.g., downloaded E2EE WebDAV attachment), optionally
    /// verifying its SHA-256 digest without re-encoding.
    public func ingestNormalizedData(
        _ data: Data,
        expectedSHA256: String? = nil,
        fileExt: String = "jpg",
        now: Date = Date()
    ) async throws -> StoredAttachment {
        guard !data.isEmpty else {
            throw AttachmentStoreError.invalidImageData
        }
        let digest = Self.sha256Hex(of: data)
        if let expectedSHA256 {
            let normalizedExpected = expectedSHA256.lowercased()
            guard digest == normalizedExpected else {
                throw AttachmentStoreError.sha256Mismatch(expected: normalizedExpected, actual: digest)
            }
        }
        let dims = Self.pixelDimensions(of: data)
        return try await persistNormalizedBytes(
            data,
            fileExt: fileExt,
            pixelWidth: dims?.width,
            pixelHeight: dims?.height,
            now: now
        )
    }

    /// Stores an already-normalized file (e.g., downloaded CloudKit `CKAsset`), optionally
    /// verifying its SHA-256 digest without re-encoding.
    public func ingestNormalizedFile(
        at sourceURL: URL,
        expectedSHA256: String? = nil,
        fileExt: String = "jpg",
        now: Date = Date()
    ) async throws -> StoredAttachment {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw AttachmentStoreError.missingSourceFile(sourceURL)
        }
        let data = try Data(contentsOf: sourceURL)
        return try await ingestNormalizedData(
            data,
            expectedSHA256: expectedSHA256,
            fileExt: fileExt,
            now: now
        )
    }

    /// Refreshes `last_accessed_at` before in-flight work (e.g., OCR or CloudKit upload).
    public func touch(sha256: String, now: Date = Date()) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE attachments SET last_accessed_at = ? WHERE sha256 = ?",
                arguments: [now.timeIntervalSince1970, sha256]
            )
        }
    }

    /// Runs two-phase race-free ref-counted garbage collection across all four referencing tables
    /// (`deal_attachments`, `action_entries`, `outbox_task_attachments`, `scan_log_attachments`)
    /// plus an orphan disk file sweep.
    @discardableResult
    public func runGarbageCollection(
        now: Date = Date(),
        graceInterval: TimeInterval = AttachmentStore.gcGraceInterval
    ) async throws -> AttachmentGCReport {
        let cutoff = now.addingTimeInterval(-max(0, graceInterval)).timeIntervalSince1970
        let gcStartGeneration = gcBarrierGeneration

        // Phase 1: Atomically identify and delete unreferenced rows inside a single write transaction.
        let protectedAtPhase1 = Array(Set(inFlightSHAs.keys).union(
            touchedAtGeneration.compactMap { $0.value > gcStartGeneration ? $0.key : nil }
        ))
        let deletedTargets: [(sha256: String, fileExt: String)] = try await dbPool.write { db in
            let exclusionClause: String
            var args: [any DatabaseValueConvertible] = [cutoff]
            if !protectedAtPhase1.isEmpty {
                let placeholders = protectedAtPhase1.map { _ in "?" }.joined(separator: ", ")
                exclusionClause = "AND attachments.sha256 NOT IN (\(placeholders))"
                args.append(contentsOf: protectedAtPhase1)
            } else {
                exclusionClause = ""
            }
            let rows = try Row.fetchAll(
                db,
                sql: """
                DELETE FROM attachments
                WHERE last_accessed_at < ?
                  \(exclusionClause)
                  AND NOT EXISTS (
                      SELECT 1 FROM deal_attachments da
                      WHERE da.attachment_sha256 = attachments.sha256 AND da.is_deleted = 0
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM action_entries ae
                      WHERE ae.attachment_sha256 = attachments.sha256 AND ae.is_deleted = 0
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM outbox_task_attachments ota
                      WHERE ota.attachment_sha256 = attachments.sha256
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM scan_log_attachments sla
                      WHERE sla.attachment_sha256 = attachments.sha256
                  )
                RETURNING sha256, file_ext
                """,
                arguments: StatementArguments(args)
            )
            return rows.map { row in
                (row["sha256"] as String, row["file_ext"] as String)
            }
        }

        // Phase 2: Post-commit disk unlink (skip any key currently in flight, touched after GC started, or re-inserted).
        let fm = FileManager.default
        let liveAfterPhase1: Set<String> = try await dbPool.read { db in
            Set(try String.fetchAll(db, sql: "SELECT sha256 FROM attachments"))
        }
        var deletedFiles = 0
        for target in deletedTargets {
            if isProtectedFromGC(sha256: target.sha256, gcStartGeneration: gcStartGeneration)
                || liveAfterPhase1.contains(target.sha256) {
                continue
            }
            let targetURL = fileURL(for: target.sha256, fileExt: target.fileExt)
            if fm.fileExists(atPath: targetURL.path) {
                try? fm.removeItem(at: targetURL)
                deletedFiles += 1
            }
        }

        // Phase 3: Orphan disk file sweep (skip any key tracked in `attachments`, currently in-flight,
        // or touched by an ingestion that ran concurrently during this GC call).
        let knownKeys: Set<String> = try await dbPool.read { db in
            let shas = try String.fetchAll(db, sql: "SELECT sha256 FROM attachments")
            return Set(shas)
        }

        var deletedOrphans = 0
        if let contents = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let graceCutoffDate = now.addingTimeInterval(-max(0, graceInterval))
            for url in contents {
                let resourceValues = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard resourceValues?.isRegularFile == true else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                guard !knownKeys.contains(stem),
                      !isProtectedFromGC(sha256: stem, gcStartGeneration: gcStartGeneration) else {
                    continue
                }
                let mtime = resourceValues?.contentModificationDate ?? .distantPast
                if mtime < graceCutoffDate {
                    try? fm.removeItem(at: url)
                    deletedOrphans += 1
                }
            }
        }

        if inFlightSHAs.isEmpty {
            touchedAtGeneration = touchedAtGeneration.filter { $0.value > gcStartGeneration }
        }

        return AttachmentGCReport(
            deletedRowCount: deletedTargets.count,
            deletedFileCount: deletedFiles,
            deletedOrphanFileCount: deletedOrphans
        )
    }

    private func isProtectedFromGC(sha256: String, gcStartGeneration: UInt64) -> Bool {
        if (inFlightSHAs[sha256] ?? 0) > 0 {
            return true
        }
        if let touchedGen = touchedAtGeneration[sha256], touchedGen > gcStartGeneration {
            return true
        }
        return false
    }

    // MARK: - Internal Helpers

    private func persistNormalizedBytes(
        _ data: Data,
        fileExt: String,
        pixelWidth: Int?,
        pixelHeight: Int?,
        now: Date
    ) async throws -> StoredAttachment {
        let sha256 = Self.sha256Hex(of: data)
        gcBarrierGeneration &+= 1
        touchedAtGeneration[sha256] = gcBarrierGeneration
        inFlightSHAs[sha256, default: 0] += 1
        defer {
            gcBarrierGeneration &+= 1
            touchedAtGeneration[sha256] = gcBarrierGeneration
            if let remaining = inFlightSHAs[sha256], remaining > 1 {
                inFlightSHAs[sha256] = remaining - 1
            } else {
                inFlightSHAs.removeValue(forKey: sha256)
            }
        }

        let targetURL = fileURL(for: sha256, fileExt: fileExt)
        if !FileManager.default.fileExists(atPath: targetURL.path) {
            try data.write(to: targetURL, options: .atomic)
        } else {
            // Refresh mtime when reusing an existing cached file so Phase 3 orphan grace checks reflect reuse.
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: targetURL.path)
        }

        let byteSize = Int64(data.count)
        let nowEpoch = now.timeIntervalSince1970
        let safeExt = fileExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let finalExt = safeExt.isEmpty ? "jpg" : safeExt

        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO attachments (
                    sha256, file_ext, byte_size, pixel_width, pixel_height, created_at, last_accessed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(sha256) DO UPDATE SET
                    last_accessed_at = MAX(attachments.last_accessed_at, excluded.last_accessed_at)
                """,
                arguments: [sha256, finalExt, byteSize, pixelWidth, pixelHeight, nowEpoch, nowEpoch]
            )
        }

        return StoredAttachment(
            sha256: sha256,
            fileExt: finalExt,
            byteSize: byteSize,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fileURL: targetURL
        )
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    internal static func normalizeImageData(_ rawData: Data) throws -> (data: Data, pixelWidth: Int, pixelHeight: Int) {
        guard !rawData.isEmpty,
              let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            throw AttachmentStoreError.invalidImageData
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AttachmentStoreError.invalidImageData
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw AttachmentStoreError.invalidImageData
        }

        // Write only JPEG compression quality; omit EXIF/GPS/TIFF metadata dictionaries for privacy.
        let destOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ]
        CGImageDestinationAddImage(dest, cgImage, destOptions as CFDictionary)
        guard CGImageDestinationFinalize(dest), outData.length > 0 else {
            throw AttachmentStoreError.invalidImageData
        }

        return (outData as Data, cgImage.width, cgImage.height)
    }

    private static func pixelDimensions(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (w, h)
    }
}
