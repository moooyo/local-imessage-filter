import CryptoKit
import Darwin
import Foundation

/// Content-addressed attachment storage at `<LibraryRoot>/attachments/<sha256>.<ext>`.
/// Writes stream to a sibling `.tmp-<uuid>` file, call `fsync`, and atomically `rename()` into place.
public final class AttachmentStore: Sendable {
    public let directoryURL: URL

    public init(libraryRoot: URL) throws {
        let dir = libraryRoot.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directoryURL = dir
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func fileURL(sha256: String, ext: String) -> URL {
        let cleanHash = sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExt = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return directoryURL.appendingPathComponent("\(cleanHash).\(cleanExt.isEmpty ? "bin" : cleanExt)")
    }

    public func fileURL(for ref: AttachmentRef) -> URL {
        fileURL(sha256: ref.sha256, ext: ref.ext)
    }

    public func exists(sha256: String, ext: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(sha256: sha256, ext: ext).path)
    }

    /// Atomically stores `data` under its SHA-256 digest and returns an `AttachmentRef`.
    /// Identical media deduplicates automatically without overwriting an already-present valid file.
    @discardableResult
    public func store(
        data: Data,
        ext: String,
        role: AttachmentRole,
        sourceId: String? = nil,
        caption: String? = nil
    ) throws -> AttachmentRef {
        let hash = Self.sha256Hex(of: data)
        let cleanExt = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let finalExt = cleanExt.isEmpty ? "bin" : cleanExt
        let destination = fileURL(sha256: hash, ext: finalExt)

        if !FileManager.default.fileExists(atPath: destination.path) {
            let tmpURL = directoryURL.appendingPathComponent(".tmp-\(UUID().uuidString)")
            try writeAtomicallyWithFsync(data: data, tempURL: tmpURL, destinationURL: destination)
        }

        return AttachmentRef(
            sha256: hash,
            ext: finalExt,
            role: role,
            sourceId: sourceId,
            caption: caption
        )
    }

    public func readData(for ref: AttachmentRef) throws -> Data {
        try Data(contentsOf: fileURL(for: ref))
    }

    /// Summary of orphaned files removed by `reclaimUnreferencedAttachments`.
    public struct ReclaimReport: Equatable, Sendable {
        public let removedAttachmentFiles: Int
        public let removedStaleTempFiles: Int

        public var totalRemoved: Int {
            removedAttachmentFiles + removedStaleTempFiles
        }
    }

    public func removeIfPresent(sha256: String, ext: String) throws {
        let url = fileURL(sha256: sha256, ext: ext)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Removes attachment files whose SHA-256 stem is absent from `referencedHashes`, as well as leftover
    /// `.tmp-*` staging files older than `staleTempAgeSeconds` (default 1 hour).
    @discardableResult
    public func reclaimUnreferencedAttachments(
        referencedHashes: Set<String>,
        staleTempAgeSeconds: TimeInterval = 3600,
        now: Date = Date()
    ) throws -> ReclaimReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else {
            return ReclaimReport(removedAttachmentFiles: 0, removedStaleTempFiles: 0)
        }
        let keep = Set(
            referencedHashes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let entries = try fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        )
        var removedAttachments = 0
        var removedTemps = 0
        for url in entries {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            if name.hasPrefix(".tmp-") {
                if let mtime = values?.contentModificationDate,
                   now.timeIntervalSince(mtime) >= staleTempAgeSeconds {
                    do {
                        try fm.removeItem(at: url)
                        removedTemps += 1
                    } catch CocoaError.fileNoSuchFile {
                        continue
                    }
                }
                continue
            }
            if name.hasPrefix(".") { continue }
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if !keep.contains(stem) && !keep.contains(name.lowercased()) {
                do {
                    try fm.removeItem(at: url)
                    removedAttachments += 1
                } catch CocoaError.fileNoSuchFile {
                    continue
                }
            }
        }
        return ReclaimReport(
            removedAttachmentFiles: removedAttachments,
            removedStaleTempFiles: removedTemps
        )
    }

    private func writeAtomicallyWithFsync(data: Data, tempURL: URL, destinationURL: URL) throws {
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var closed = false
        defer {
            if !closed { Darwin.close(fd) }
        }

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    try? FileManager.default.removeItem(at: tempURL)
                    throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
                }
                offset += written
            }
        }

        if Darwin.fsync(fd) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: tempURL)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        Darwin.close(fd)
        closed = true

        if Darwin.rename(tempURL.path, destinationURL.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: tempURL)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}
