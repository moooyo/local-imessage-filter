import Darwin
import Foundation
import SQLite3

/// Zero-plaintext, on-demand read-only SQLite VFS (`"dealradar_wx_ro"`) that decrypts 4096-byte SQLCipher 4
/// pages directly from WeChat's source `.db` and `-wal` files via thread-safe `pread()` syscalls.
///
/// Architecture properties:
/// - **Zero plaintext on disk**: WeChat messages never materialize as unencrypted `.db` files in `~/Library/Caches`.
/// - **Zero `mmap` / zero `SIGBUS`**: uses `pread()` only, immune to concurrent SQLite WAL truncation.
/// - **Zero 500MB file copies**: 5-second polls decrypt only the ~4–16 B-tree pages SQLite actually touches.
/// - **Authentic WAL-mode safety**: validates SQLite's cumulative WAL checksums (`walChecksumBytes`), stops at the
///   first salt/checksum mismatch (no half-transactions), honors exact commit-boundary truncation, and patches
///   decrypted Page 0 bytes `18..19` from `(2, 2)` to `(1, 1)` so SQLite opens snapshots cleanly with no `-shm`.
public enum WeChatSQLCipherVFS {
    public static let vfsName = "dealradar_wx_ro"

    private static let walHeaderSize = 32
    private static let walFrameHeaderSize = 24
    private static let walFrameSize = walFrameHeaderSize + WeChatSQLCipherDecryptor.pageSize // 4120
    private static let walMagicLE: UInt32 = 0x377F_0682
    private static let walMagicBE: UInt32 = 0x377F_0683
    private static let maxWALSnapshotBytes: UInt64 = 64 * 1024 * 1024 // 64 MB in-memory WAL snapshot cap
    private static let maxCachedPagesPerOpen = 256 // ~1 MB RAM per open shard handle
    private static let ioErrRead: Int32 = SQLITE_IOERR | (1 << 8)
    private static let ioErrShortRead: Int32 = SQLITE_IOERR | (2 << 8)
    private static let ioErrFstat: Int32 = SQLITE_IOERR | (7 << 8)

    // MARK: - Open Session Descriptor & Global Registry

    final class OpenSession: @unchecked Sendable {
        let dbFD: Int32
        let walFD: Int32 // -1 if no WAL present or served from `walSnapshotData`
        let walSnapshotData: Data? // Immutable in-memory snapshot of `-wal` (when <= 64 MB) to eliminate live torn reads
        let isPlaintext: Bool
        let keys: WeChatSQLCipherDecryptor.DerivedKeys?
        let walPageMap: [UInt32: UInt64] // 1-indexed page number -> byte offset of 4096B page inside WAL
        let logicalFileSize: UInt64

        private let cacheLock = NSLock()
        private var pageCache: [Int: Data] = [:]
        private var cacheOrder: [Int] = []
        private var isClosed = false

        init(
            dbFD: Int32,
            walFD: Int32,
            walSnapshotData: Data?,
            isPlaintext: Bool,
            keys: WeChatSQLCipherDecryptor.DerivedKeys?,
            walPageMap: [UInt32: UInt64],
            logicalFileSize: UInt64
        ) {
            self.dbFD = dbFD
            self.walFD = walFD
            self.walSnapshotData = walSnapshotData
            self.isPlaintext = isPlaintext
            self.keys = keys
            self.walPageMap = walPageMap
            self.logicalFileSize = logicalFileSize
        }

        func close() {
            cacheLock.lock()
            let shouldClose = !isClosed
            isClosed = true
            pageCache.removeAll()
            cacheOrder.removeAll()
            cacheLock.unlock()

            if shouldClose {
                if dbFD >= 0 { Darwin.close(dbFD) }
                if walFD >= 0 { Darwin.close(walFD) }
            }
        }

        deinit {
            close()
        }

        func readBytes(offset: Int64, length: Int, into dst: UnsafeMutableRawPointer) -> Int32 {
            guard offset >= 0, length >= 0 else { return WeChatSQLCipherVFS.ioErrRead }
            if length == 0 { return SQLITE_OK }
            let uOffset = UInt64(offset)
            let uLen = UInt64(length)

            if uOffset >= logicalFileSize {
                memset(dst, 0, length)
                return WeChatSQLCipherVFS.ioErrShortRead
            }

            let readable = Int(min(uLen, logicalFileSize - uOffset))
            let pageSize = UInt64(WeChatSQLCipherDecryptor.pageSize)
            let startPage = Int(uOffset / pageSize)
            let endPage = Int((uOffset + UInt64(readable) - 1) / pageSize)

            var dstOffset = 0
            for pageIdx in startPage...endPage {
                guard let pageData = loadDecryptedPage(pageIndex: pageIdx) else {
                    return WeChatSQLCipherVFS.ioErrRead
                }
                let pageStartByte = UInt64(pageIdx) * pageSize
                let sliceStart = pageIdx == startPage ? Int(uOffset - pageStartByte) : 0
                let remaining = readable - dstOffset
                let available = max(0, pageData.count - sliceStart)
                let copyCount = min(remaining, available)
                if copyCount > 0 {
                    pageData.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        memcpy(dst.advanced(by: dstOffset), base.advanced(by: sliceStart), copyCount)
                    }
                    dstOffset += copyCount
                }
            }

            if readable < length {
                memset(dst.advanced(by: readable), 0, length - readable)
                return WeChatSQLCipherVFS.ioErrShortRead
            }
            return SQLITE_OK
        }

        private func loadDecryptedPage(pageIndex: Int) -> Data? {
            cacheLock.lock()
            if let cached = pageCache[pageIndex] {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()

            let pageSize = WeChatSQLCipherDecryptor.pageSize
            let pageNum1 = UInt32(pageIndex + 1)
            let rawPage: Data?
            if let walOffset = walPageMap[pageNum1] {
                if let walSnapshotData {
                    let start = Int(walOffset)
                    let end = start + pageSize
                    if start >= 0 && end <= walSnapshotData.count {
                        rawPage = walSnapshotData.subdata(in: start..<end)
                    } else {
                        rawPage = nil
                    }
                } else if walFD >= 0 {
                    rawPage = Self.preadExact(fd: walFD, offset: walOffset, count: pageSize)
                } else {
                    rawPage = nil
                }
            } else {
                rawPage = Self.preadExact(fd: dbFD, offset: UInt64(pageIndex) * UInt64(pageSize), count: pageSize)
            }
            guard let rawPage, rawPage.count == pageSize else { return nil }

            var decrypted: Data
            if isPlaintext {
                decrypted = rawPage
                if pageIndex == 0 && decrypted.count >= 20 {
                    decrypted[18] = 1
                    decrypted[19] = 1
                }
            } else {
                guard let keys else { return nil }
                guard let plain = try? WeChatSQLCipherDecryptor.decryptPage(rawPage, pageIndex: pageIndex, keys: keys) else {
                    return nil
                }
                decrypted = plain
            }

            cacheLock.lock()
            if !isClosed {
                if pageCache[pageIndex] == nil {
                    cacheOrder.append(pageIndex)
                    if cacheOrder.count > maxCachedPagesPerOpen {
                        let evicted = cacheOrder.removeFirst()
                        pageCache.removeValue(forKey: evicted)
                    }
                }
                pageCache[pageIndex] = decrypted
            }
            cacheLock.unlock()
            return decrypted
        }

        static func preadExact(fd: Int32, offset: UInt64, count: Int) -> Data? {
            var buffer = Data(count: count)
            var totalRead = 0
            let ok: Bool = buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return false }
                while totalRead < count {
                    let n = Darwin.pread(fd, base.advanced(by: totalRead), count - totalRead, off_t(offset) + off_t(totalRead))
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { break }
                    totalRead += n
                }
                return true
            }
            guard ok, totalRead > 0 else { return nil }
            buffer.count = totalRead
            return buffer
        }
    }

    // MARK: - C VFS Interop Storage

    private struct VFSFileHandle {
        var base: sqlite3_file
        var sessionPtr: UnsafeMutableRawPointer? // Unmanaged<OpenSession>
    }

    private final class RegistryBox: @unchecked Sendable {
        let lock = NSLock()
        var registered = false
        var sessionsByPath: [String: OpenSession] = [:]
        var vfsPtr: UnsafeMutablePointer<sqlite3_vfs>?
        var ioMethodsPtr: UnsafeMutablePointer<sqlite3_io_methods>?
        var vfsNameCStr: UnsafeMutablePointer<CChar>?
        var parentVFS: UnsafeMutablePointer<sqlite3_vfs>?
    }

    private static let registry = RegistryBox()

    public static func registerIfNeeded() {
        registry.lock.lock()
        defer { registry.lock.unlock() }
        guard !registry.registered else { return }

        let parent = sqlite3_vfs_find(nil)
        registry.parentVFS = parent
        let nameCStr = strdup(vfsName)
        registry.vfsNameCStr = nameCStr

        let methodsPtr = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        methodsPtr.initialize(to: sqlite3_io_methods(
            iVersion: 1,
            xClose: { filePtr in
                guard let filePtr else { return SQLITE_OK }
                let handle = filePtr.withMemoryRebound(to: VFSFileHandle.self, capacity: 1) { $0 }
                if let ptr = handle.pointee.sessionPtr {
                    let session = Unmanaged<OpenSession>.fromOpaque(ptr).takeRetainedValue()
                    session.close()
                    handle.pointee.sessionPtr = nil
                }
                return SQLITE_OK
            },
            xRead: { filePtr, dst, amount, offset in
                guard let filePtr, let dst else { return WeChatSQLCipherVFS.ioErrRead }
                let handle = filePtr.withMemoryRebound(to: VFSFileHandle.self, capacity: 1) { $0 }
                guard let ptr = handle.pointee.sessionPtr else { return WeChatSQLCipherVFS.ioErrRead }
                let session = Unmanaged<OpenSession>.fromOpaque(ptr).takeUnretainedValue()
                return session.readBytes(offset: offset, length: Int(amount), into: dst)
            },
            xWrite: { _, _, _, _ in SQLITE_READONLY },
            xTruncate: { _, _ in SQLITE_READONLY },
            xSync: { _, _ in SQLITE_OK },
            xFileSize: { filePtr, outSize in
                guard let filePtr, let outSize else { return WeChatSQLCipherVFS.ioErrFstat }
                let handle = filePtr.withMemoryRebound(to: VFSFileHandle.self, capacity: 1) { $0 }
                guard let ptr = handle.pointee.sessionPtr else { return WeChatSQLCipherVFS.ioErrFstat }
                let session = Unmanaged<OpenSession>.fromOpaque(ptr).takeUnretainedValue()
                outSize.pointee = sqlite3_int64(session.logicalFileSize)
                return SQLITE_OK
            },
            xLock: { _, _ in SQLITE_OK },
            xUnlock: { _, _ in SQLITE_OK },
            xCheckReservedLock: { _, outRes in
                outRes?.pointee = 0
                return SQLITE_OK
            },
            xFileControl: { _, _, _ in SQLITE_NOTFOUND },
            xSectorSize: { _ in Int32(WeChatSQLCipherDecryptor.pageSize) },
            xDeviceCharacteristics: { _ in SQLITE_IOCAP_IMMUTABLE },
            xShmMap: nil,
            xShmLock: nil,
            xShmBarrier: nil,
            xShmUnmap: nil,
            xFetch: nil,
            xUnfetch: nil
        ))
        registry.ioMethodsPtr = methodsPtr

        let vfsPtr = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfsPtr.initialize(to: sqlite3_vfs(
            iVersion: 1,
            szOsFile: Int32(MemoryLayout<VFSFileHandle>.size),
            mxPathname: 512,
            pNext: nil,
            zName: UnsafePointer(nameCStr),
            pAppData: nil,
            xOpen: { _, zName, filePtr, _, outFlags in
                guard let zName, let filePtr else { return SQLITE_CANTOPEN }
                let path = String(cString: zName)
                WeChatSQLCipherVFS.registry.lock.lock()
                let session = WeChatSQLCipherVFS.registry.sessionsByPath.removeValue(forKey: path)
                let ioMethods = WeChatSQLCipherVFS.registry.ioMethodsPtr
                WeChatSQLCipherVFS.registry.lock.unlock()
                guard let session, let ioMethods else { return SQLITE_CANTOPEN }

                let handle = filePtr.withMemoryRebound(to: VFSFileHandle.self, capacity: 1) { $0 }
                handle.pointee.base.pMethods = UnsafePointer(ioMethods)
                handle.pointee.sessionPtr = Unmanaged.passRetained(session).toOpaque()
                outFlags?.pointee = SQLITE_OPEN_READONLY
                return SQLITE_OK
            },
            xDelete: { _, _, _ in SQLITE_READONLY },
            xAccess: { _, _, _, outRes in
                outRes?.pointee = 0
                return SQLITE_OK
            },
            xFullPathname: { _, zName, nOut, zOut in
                guard let zName, let zOut, nOut > 0 else { return SQLITE_CANTOPEN }
                let path = String(cString: zName)
                let utf8 = Array(path.utf8)
                let copyLen = min(utf8.count, Int(nOut) - 1)
                for i in 0..<copyLen {
                    zOut[i] = CChar(bitPattern: utf8[i])
                }
                zOut[copyLen] = 0
                return SQLITE_OK
            },
            xDlOpen: nil,
            xDlError: nil,
            xDlSym: nil,
            xDlClose: nil,
            xRandomness: { _, nByte, zOut in
                if let parent = WeChatSQLCipherVFS.registry.parentVFS, let fn = parent.pointee.xRandomness {
                    return fn(parent, nByte, zOut)
                }
                return 0
            },
            xSleep: { _, microsec in
                if let parent = WeChatSQLCipherVFS.registry.parentVFS, let fn = parent.pointee.xSleep {
                    return fn(parent, microsec)
                }
                return 0
            },
            xCurrentTime: { _, outTime in
                if let parent = WeChatSQLCipherVFS.registry.parentVFS, let fn = parent.pointee.xCurrentTime {
                    return fn(parent, outTime)
                }
                return SQLITE_OK
            },
            xGetLastError: { _, _, _ in 0 },
            xCurrentTimeInt64: nil,
            xSetSystemCall: nil,
            xGetSystemCall: nil,
            xNextSystemCall: nil
        ))
        registry.vfsPtr = vfsPtr

        sqlite3_vfs_register(vfsPtr, 0)
        registry.registered = true
    }

    // MARK: - Build Session (Verify Page 0 HMAC + Stream WAL With Cumulative Checksum)

    static func openSession(sourceDBURL: URL, rawKey: Data) throws -> (virtualPath: String, dbPtr: OpaquePointer) {
        registerIfNeeded()

        let dbFD = Darwin.open(sourceDBURL.path, O_RDONLY)
        guard dbFD >= 0 else {
            throw WeChatReaderError.databaseNotAccessible("无法打开微信数据库：\(sourceDBURL.lastPathComponent)")
        }

        var st = stat()
        guard Darwin.fstat(dbFD, &st) == 0 else {
            Darwin.close(dbFD)
            throw WeChatDecryptError.ioFailed("fstat failed on \(sourceDBURL.lastPathComponent)")
        }
        let dbFileSize = UInt64(max(0, st.st_size))
        let pageSize = WeChatSQLCipherDecryptor.pageSize
        guard dbFileSize >= UInt64(WeChatSQLCipherDecryptor.saltSize),
              let firstPage = OpenSession.preadExact(fd: dbFD, offset: 0, count: min(pageSize, Int(dbFileSize))) else {
            Darwin.close(dbFD)
            throw WeChatDecryptError.fileTooSmall
        }

        let isPlaintext = firstPage.prefix(WeChatSQLCipherDecryptor.saltSize) == WeChatSQLCipherDecryptor.sqliteHeader
        let keys: WeChatSQLCipherDecryptor.DerivedKeys?
        if isPlaintext {
            keys = nil
        } else {
            guard firstPage.count == pageSize else {
                Darwin.close(dbFD)
                throw WeChatDecryptError.fileTooSmall
            }
            let salt = Data(firstPage.prefix(WeChatSQLCipherDecryptor.saltSize))
            do {
                let derived = try WeChatSQLCipherDecryptor.deriveKeys(rawKey: rawKey, salt: salt)
                // Always verify Page 0 HMAC immediately so wrong keys fail fast and cleanly!
                _ = try WeChatSQLCipherDecryptor.decryptPage(firstPage, pageIndex: 0, keys: derived)
                keys = derived
            } catch {
                Darwin.close(dbFD)
                throw error
            }
        }

        // Open optional sibling `-wal`. Snapshot into memory when <= 64 MB so concurrent WeChat
        // WAL checkpoints/truncations cannot cause torn reads mid-query; fall back to `pread(walFD)` only > 64 MB.
        let walPath = sourceDBURL.path + "-wal"
        let rawWALFD = Darwin.open(walPath, O_RDONLY)
        var sessionWALFD: Int32 = -1
        var walSnapshotData: Data?
        var walPageMap: [UInt32: UInt64] = [:]
        var logicalSize = dbFileSize

        if rawWALFD >= 0 {
            var walStat = stat()
            let walSize: UInt64 = (Darwin.fstat(rawWALFD, &walStat) == 0) ? UInt64(max(0, walStat.st_size)) : 0
            var rawWALFDClosed = false
            do {
                if walSize >= UInt64(walHeaderSize) && walSize <= maxWALSnapshotBytes {
                    let snapshot = OpenSession.preadExact(fd: rawWALFD, offset: 0, count: Int(walSize))
                    Darwin.close(rawWALFD)
                    rawWALFDClosed = true
                    if let snapshot, snapshot.count >= walHeaderSize {
                        let parsedWAL = try indexWALFrames(data: snapshot)
                        walPageMap = parsedWAL.pageMap
                        if !walPageMap.isEmpty {
                            walSnapshotData = snapshot
                        }
                        if let commitDBPages = parsedWAL.lastCommitDBPages, commitDBPages > 0 {
                            logicalSize = UInt64(commitDBPages) * UInt64(pageSize)
                        }
                    }
                } else if walSize > maxWALSnapshotBytes {
                    let parsedWAL = try indexWALFrames(walFD: rawWALFD)
                    walPageMap = parsedWAL.pageMap
                    if let commitDBPages = parsedWAL.lastCommitDBPages, commitDBPages > 0 {
                        logicalSize = UInt64(commitDBPages) * UInt64(pageSize)
                    }
                    if walPageMap.isEmpty {
                        Darwin.close(rawWALFD)
                        rawWALFDClosed = true
                    } else {
                        sessionWALFD = rawWALFD
                    }
                } else {
                    Darwin.close(rawWALFD)
                    rawWALFDClosed = true
                }
            } catch {
                if !rawWALFDClosed {
                    Darwin.close(rawWALFD)
                }
                Darwin.close(dbFD)
                throw error
            }
        }

        let session = OpenSession(
            dbFD: dbFD,
            walFD: sessionWALFD,
            walSnapshotData: walSnapshotData,
            isPlaintext: isPlaintext,
            keys: keys,
            walPageMap: walPageMap,
            logicalFileSize: logicalSize
        )
        let virtualPath = "/wxvfs/\(UUID().uuidString)/\(sourceDBURL.lastPathComponent)"
        registry.lock.lock()
        registry.sessionsByPath[virtualPath] = session
        registry.lock.unlock()

        var dbPtr: OpaquePointer?
        let rc = sqlite3_open_v2(virtualPath, &dbPtr, SQLITE_OPEN_READONLY, vfsName)
        guard rc == SQLITE_OK, let openedDB = dbPtr else {
            registry.lock.lock()
            let residual = registry.sessionsByPath.removeValue(forKey: virtualPath)
            registry.lock.unlock()
            residual?.close()
            if let dbPtr { sqlite3_close(dbPtr) }
            throw WeChatDecryptError.ioFailed("sqlite3_open_v2 failed (code \(rc))")
        }
        // Keep SQLite's transient sort/temp B-trees strictly in RAM so large `ORDER BY` queries
        // across 30k+ WeChat messages never spill to disk or fail with SQLITE_CANTOPEN (14) on this read-only VFS.
        sqlite3_exec(openedDB, "PRAGMA temp_store = MEMORY;", nil, nil, nil)
        return (virtualPath, openedDB)
    }

    /// Parses WAL frames directly from an immutable in-memory WAL snapshot, strictly enforcing both
    /// WAL header checksums (failing closed on mismatch) and SQLite's cumulative per-frame checksums.
    public static func indexWALFrames(data: Data) throws -> (pageMap: [UInt32: UInt64], lastCommitDBPages: UInt32?) {
        guard data.count >= walHeaderSize else { return ([:], nil) }

        let magic = readUInt32BE(data, at: 0)
        guard magic == walMagicLE || magic == walMagicBE else {
            throw WeChatDecryptError.invalidWALHeader
        }
        let isBigEndianChecksum = (magic == walMagicBE)
        let walSalt1 = readUInt32BE(data, at: 16)
        let walSalt2 = readUInt32BE(data, at: 20)
        let storedHeaderCksum1 = readUInt32BE(data, at: 24)
        let storedHeaderCksum2 = readUInt32BE(data, at: 28)

        let headerCksum = WeChatSQLCipherDecryptor.walChecksumBytes(
            data.prefix(24),
            initial: (0, 0),
            bigEndian: isBigEndianChecksum
        )
        // Fail closed on WAL header checksum mismatch (corrupt or mid-checkpoint WAL):
        // never disable frame checksum validation or apply unverified frames.
        guard headerCksum.0 == storedHeaderCksum1 && headerCksum.1 == storedHeaderCksum2 else {
            return ([:], nil)
        }
        var runningCksum = headerCksum

        let totalFrames = (data.count - walHeaderSize) / walFrameSize
        guard totalFrames > 0 else { return ([:], nil) }

        var committedMap: [UInt32: UInt64] = [:]
        var stagedFrames: [(pageNum: UInt32, pageOffset: UInt64)] = []
        var lastCommitDBPages: UInt32?

        for frameIdx in 0..<totalFrames {
            let rel = walHeaderSize + frameIdx * walFrameSize
            let pageNumber = readUInt32BE(data, at: rel)
            let commitSize = readUInt32BE(data, at: rel + 4)
            let frameSalt1 = readUInt32BE(data, at: rel + 8)
            let frameSalt2 = readUInt32BE(data, at: rel + 12)
            let storedCksum1 = readUInt32BE(data, at: rel + 16)
            let storedCksum2 = readUInt32BE(data, at: rel + 20)

            guard pageNumber > 0 && pageNumber <= 2_000_000
                && frameSalt1 == walSalt1 && frameSalt2 == walSalt2 else {
                break
            }

            let pageSliceStart = rel + walFrameHeaderSize
            let pageSliceEnd = pageSliceStart + WeChatSQLCipherDecryptor.pageSize
            let afterHeader = WeChatSQLCipherDecryptor.walChecksumBytes(
                data.subdata(in: rel..<(rel + 8)),
                initial: runningCksum,
                bigEndian: isBigEndianChecksum
            )
            let afterPage = WeChatSQLCipherDecryptor.walChecksumBytes(
                data.subdata(in: pageSliceStart..<pageSliceEnd),
                initial: afterHeader,
                bigEndian: isBigEndianChecksum
            )
            guard afterPage.0 == storedCksum1 && afterPage.1 == storedCksum2 else {
                break
            }
            runningCksum = afterPage

            stagedFrames.append((pageNumber, UInt64(pageSliceStart)))

            if commitSize > 0 {
                for f in stagedFrames {
                    committedMap[f.pageNum] = f.pageOffset
                }
                stagedFrames.removeAll(keepingCapacity: true)
                lastCommitDBPages = commitSize
            }
        }

        // Prune any pages beyond final committed DB size (handles committed shrinks).
        if let maxPages = lastCommitDBPages {
            committedMap = committedMap.filter { $0.key <= maxPages }
        }
        return (committedMap, lastCommitDBPages)
    }

    /// Streams WAL frames via `pread()` in fixed chunks (fallback for WAL files > 64 MB),
    /// strictly enforcing WAL header checksums (failing closed on mismatch) and SQLite's cumulative
    /// WAL frame checksums. Stops immediately (`break`) at the first invalid or salt-mismatched frame.
    static func indexWALFrames(walFD: Int32) throws -> (pageMap: [UInt32: UInt64], lastCommitDBPages: UInt32?) {
        var st = stat()
        guard Darwin.fstat(walFD, &st) == 0 else { return ([:], nil) }
        let walSize = UInt64(max(0, st.st_size))
        guard walSize >= UInt64(walHeaderSize) else { return ([:], nil) }

        guard let header = OpenSession.preadExact(fd: walFD, offset: 0, count: walHeaderSize),
              header.count == walHeaderSize else {
            return ([:], nil)
        }

        let magic = readUInt32BE(header, at: 0)
        guard magic == walMagicLE || magic == walMagicBE else {
            throw WeChatDecryptError.invalidWALHeader
        }
        let isBigEndianChecksum = (magic == walMagicBE)
        let walSalt1 = readUInt32BE(header, at: 16)
        let walSalt2 = readUInt32BE(header, at: 20)
        let storedHeaderCksum1 = readUInt32BE(header, at: 24)
        let storedHeaderCksum2 = readUInt32BE(header, at: 28)

        let headerCksum = WeChatSQLCipherDecryptor.walChecksumBytes(
            header.prefix(24),
            initial: (0, 0),
            bigEndian: isBigEndianChecksum
        )
        // Fail closed on WAL header checksum mismatch: never silently disable frame checksum validation.
        guard headerCksum.0 == storedHeaderCksum1 && headerCksum.1 == storedHeaderCksum2 else {
            return ([:], nil)
        }
        var runningCksum = headerCksum

        let totalFrames = Int((walSize - UInt64(walHeaderSize)) / UInt64(walFrameSize))
        guard totalFrames > 0 else { return ([:], nil) }

        var committedMap: [UInt32: UInt64] = [:]
        var stagedFrames: [(pageNum: UInt32, pageOffset: UInt64)] = []
        var lastCommitDBPages: UInt32?

        let framesPerChunk = 64 // ~264 KB buffer
        var frameIdx = 0
        while frameIdx < totalFrames {
            let chunkFrames = min(framesPerChunk, totalFrames - frameIdx)
            let chunkOffset = UInt64(walHeaderSize) + UInt64(frameIdx) * UInt64(walFrameSize)
            let chunkBytes = chunkFrames * walFrameSize
            guard let chunk = OpenSession.preadExact(fd: walFD, offset: chunkOffset, count: chunkBytes),
                  chunk.count == chunkBytes else {
                break
            }

            var stoppedEarly = false
            for localIdx in 0..<chunkFrames {
                let rel = localIdx * walFrameSize
                let pageNumber = readUInt32BE(chunk, at: rel)
                let commitSize = readUInt32BE(chunk, at: rel + 4)
                let frameSalt1 = readUInt32BE(chunk, at: rel + 8)
                let frameSalt2 = readUInt32BE(chunk, at: rel + 12)
                let storedCksum1 = readUInt32BE(chunk, at: rel + 16)
                let storedCksum2 = readUInt32BE(chunk, at: rel + 20)

                guard pageNumber > 0 && pageNumber <= 2_000_000
                    && frameSalt1 == walSalt1 && frameSalt2 == walSalt2 else {
                    stoppedEarly = true
                    break
                }

                let pageSliceStart = rel + walFrameHeaderSize
                let pageSliceEnd = pageSliceStart + WeChatSQLCipherDecryptor.pageSize
                let afterHeader = WeChatSQLCipherDecryptor.walChecksumBytes(
                    chunk.subdata(in: rel..<(rel + 8)),
                    initial: runningCksum,
                    bigEndian: isBigEndianChecksum
                )
                let afterPage = WeChatSQLCipherDecryptor.walChecksumBytes(
                    chunk.subdata(in: pageSliceStart..<pageSliceEnd),
                    initial: afterHeader,
                    bigEndian: isBigEndianChecksum
                )
                guard afterPage.0 == storedCksum1 && afterPage.1 == storedCksum2 else {
                    stoppedEarly = true
                    break
                }
                runningCksum = afterPage

                let absPageOffset = chunkOffset + UInt64(pageSliceStart)
                stagedFrames.append((pageNumber, absPageOffset))

                if commitSize > 0 {
                    for f in stagedFrames {
                        committedMap[f.pageNum] = f.pageOffset
                    }
                    stagedFrames.removeAll(keepingCapacity: true)
                    lastCommitDBPages = commitSize
                }
            }

            if stoppedEarly { break }
            frameIdx += chunkFrames
        }

        // Prune any pages beyond final committed DB size (handles committed shrinks).
        if let maxPages = lastCommitDBPages {
            committedMap = committedMap.filter { $0.key <= maxPages }
        }
        return (committedMap, lastCommitDBPages)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }
}

// MARK: - Lightweight Safe Read-Only SQLite Connection Wrapper Over `WeChatSQLCipherVFS`

public final class WeChatReadOnlySQLite {
    private var db: OpaquePointer?

    public init(sourceDBURL: URL, rawKey: Data) throws {
        let (_, opened) = try WeChatSQLCipherVFS.openSession(sourceDBURL: sourceDBURL, rawKey: rawKey)
        self.db = opened
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public enum BindValue {
        case int64(Int64)
        case text(String)
    }

    public struct SQLRow {
        private let valuesByIndex: [Any?]
        private let indexByName: [String: Int]

        init(values: [Any?], names: [String]) {
            self.valuesByIndex = values
            var map: [String: Int] = [:]
            for (i, n) in names.enumerated() { map[n] = i }
            self.indexByName = map
        }

        public func int64(_ col: String) -> Int64? {
            guard let i = indexByName[col], let v = valuesByIndex[i] else { return nil }
            if let n = v as? Int64 { return n }
            if let s = v as? String { return Int64(s) }
            return nil
        }

        public func string(_ col: String) -> String? {
            guard let i = indexByName[col], let v = valuesByIndex[i] else { return nil }
            if let s = v as? String { return s }
            if let d = v as? Data { return String(decoding: d, as: UTF8.self) }
            if let n = v as? Int64 { return String(n) }
            return nil
        }

        public func data(_ col: String) -> Data? {
            guard let i = indexByName[col], let v = valuesByIndex[i] else { return nil }
            if let d = v as? Data { return d }
            if let s = v as? String { return Data(s.utf8) }
            return nil
        }
    }

    public func query(_ sql: String, bindings: [BindValue] = []) throws -> [SQLRow] {
        guard let db else { throw WeChatDecryptError.ioFailed("SQLite handle closed") }
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw WeChatDecryptError.ioFailed("SQL prepare failed (\(prepRC)): \(msg)")
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindings.enumerated() {
            let bindIdx = Int32(idx + 1)
            switch val {
            case .int64(let n):
                sqlite3_bind_int64(stmt, bindIdx, n)
            case .text(let s):
                _ = s.withCString { cstr in
                    sqlite3_bind_text(stmt, bindIdx, cstr, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }
        }

        let colCount = Int(sqlite3_column_count(stmt))
        let colNames: [String] = (0..<colCount).map { i in
            sqlite3_column_name(stmt, Int32(i)).map { String(cString: $0) } ?? "col_\(i)"
        }

        var rows: [SQLRow] = []
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                var vals: [Any?] = []
                vals.reserveCapacity(colCount)
                for i in 0..<colCount {
                    let ci = Int32(i)
                    switch sqlite3_column_type(stmt, ci) {
                    case SQLITE_NULL:
                        vals.append(nil)
                    case SQLITE_INTEGER:
                        vals.append(sqlite3_column_int64(stmt, ci))
                    case SQLITE_FLOAT:
                        vals.append(sqlite3_column_double(stmt, ci))
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(stmt, ci) {
                            let len = Int(sqlite3_column_bytes(stmt, ci))
                            vals.append(Data(bytes: ptr, count: len))
                        } else {
                            vals.append(Data())
                        }
                    case SQLITE_BLOB:
                        let len = Int(sqlite3_column_bytes(stmt, ci))
                        if len > 0, let ptr = sqlite3_column_blob(stmt, ci) {
                            vals.append(Data(bytes: ptr, count: len))
                        } else {
                            vals.append(Data())
                        }
                    default:
                        vals.append(nil)
                    }
                }
                rows.append(SQLRow(values: vals, names: colNames))
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw WeChatDecryptError.ioFailed("SQL step failed (\(stepRC)): \(msg)")
            }
        }
        return rows
    }

    public func tableExists(_ name: String) throws -> Bool {
        let rows = try query(
            "SELECT 1 AS ok FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
            bindings: [.text(name)]
        )
        return !rows.isEmpty
    }

    public func tableColumns(_ name: String) throws -> Set<String> {
        let rows = try query("SELECT name FROM pragma_table_info('\(name)')")
        return Set(rows.compactMap { $0.string("name") })
    }
}
