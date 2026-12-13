import CommonCrypto
import CryptoKit
import CZstdDecompress
import Foundation

// MARK: - Zstd Decompression (WeChat 4.x WCDB_CT == 4 / Magic 28 B5 2F FD)

public enum WeChatZstd {
    public static let magicBytes: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    public static func isZstdCompressed(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data[data.startIndex] == magicBytes[0]
            && data[data.startIndex + 1] == magicBytes[1]
            && data[data.startIndex + 2] == magicBytes[2]
            && data[data.startIndex + 3] == magicBytes[3]
    }

    public static func decompress(_ data: Data, maxOutputBytes: Int = 16 * 1024 * 1024) -> Data? {
        guard !data.isEmpty else { return Data() }

        let knownSize: UInt64 = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return UInt64.max }
            return ZSTD_getFrameContentSize(base, rawBuf.count)
        }

        // Reject frames explicitly declaring a decompressed size above the safety cap before streaming.
        if knownSize != ZSTD_CONTENTSIZE_UNKNOWN
            && knownSize != ZSTD_CONTENTSIZE_ERROR
            && knownSize > UInt64(maxOutputBytes) {
            return nil
        }

        // Fast path when Zstd frame declares exact uncompressed content size.
        if knownSize != ZSTD_CONTENTSIZE_UNKNOWN
            && knownSize != ZSTD_CONTENTSIZE_ERROR {
            let targetCount = Int(knownSize)
            if targetCount == 0 { return Data() }
            var output = Data(count: targetCount)
            let decoded: Int = data.withUnsafeBytes { srcBuf in
                output.withUnsafeMutableBytes { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return Int.max }
                    return ZSTD_decompress(dst, targetCount, src, srcBuf.count)
                }
            }
            if ZSTD_isError(decoded) == 0 {
                output.count = decoded
                return output
            }
            return nil
        }

        // Streaming path for frames with unknown content size: drain buffered output until `rc == 0`.
        guard let dstream = ZSTD_createDStream() else { return nil }
        defer { ZSTD_freeDStream(dstream) }

        let initResult = ZSTD_initDStream(dstream)
        guard ZSTD_isError(initResult) == 0 else { return nil }

        let chunkSize = max(4096, Int(ZSTD_DStreamOutSize()))
        var outChunk = [UInt8](repeating: 0, count: chunkSize)
        var accumulated = Data()

        let ok: Bool = data.withUnsafeBytes { srcBuf in
            guard let srcBase = srcBuf.baseAddress else { return false }
            var inBuffer = ZSTD_inBuffer(src: srcBase, size: srcBuf.count, pos: 0)
            while true {
                var produced = 0
                let rc: Int = outChunk.withUnsafeMutableBytes { outRaw in
                    var outBuffer = ZSTD_outBuffer(dst: outRaw.baseAddress, size: chunkSize, pos: 0)
                    let code = ZSTD_decompressStream(dstream, &outBuffer, &inBuffer)
                    produced = outBuffer.pos
                    return code
                }
                if ZSTD_isError(rc) != 0 { return false }
                if produced > 0 {
                    if accumulated.count + produced > maxOutputBytes { return false }
                    accumulated.append(contentsOf: outChunk[0..<produced])
                }
                if rc == 0 {
                    return true
                }
                // Truncated/incomplete frame: no remaining input and decoder produced no buffered bytes.
                if inBuffer.pos >= inBuffer.size && produced == 0 {
                    return false
                }
            }
        }
        return ok ? accumulated : nil
    }
}

// MARK: - SQLCipher 4 Page & WAL Decryption (WeChat macOS >= 4.1.7)

public enum WeChatDecryptError: Error, LocalizedError, Equatable {
    case invalidRawKeyFormat
    case fileTooSmall
    case alreadyPlaintext
    case hmacVerificationFailed(pageIndex: Int)
    case aesDecryptFailed(pageIndex: Int, status: Int32)
    case pbkdf2Failed(status: Int32)
    case invalidWALHeader
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRawKeyFormat:
            "微信数据库密钥格式无效（应为 64 位十六进制字符）"
        case .fileTooSmall:
            "微信数据库文件过小，无法读取加密头"
        case .alreadyPlaintext:
            "数据库已是明文 SQLite"
        case .hmacVerificationFailed(let page):
            "第 \(page) 页 HMAC 校验失败（请核对微信数据库密钥是否正确）"
        case .aesDecryptFailed(let page, let status):
            "第 \(page) 页 AES-256-CBC 解密失败（CCCryptorStatus \(status)）"
        case .pbkdf2Failed(let status):
            "PBKDF2 密钥派生失败（CCStatus \(status)）"
        case .invalidWALHeader:
            "WAL 日志头格式无效"
        case .ioFailed(let msg):
            "读写解密缓存失败：\(msg)"
        }
    }
}

/// Pure-Swift SQLCipher 4 decryptor matching macOS WeChat 4.1.7+ (`MACOS_4_1_7_31`) page & WAL layout.
public enum WeChatSQLCipherDecryptor {
    public static let pageSize = 4096
    public static let kdfIterations: UInt32 = 256_000
    public static let keySize = 32
    public static let saltSize = 16
    public static let ivSize = 16
    public static let hmacSize = 64
    public static let reserveSize = ivSize + hmacSize // 80 bytes
    public static let sqliteHeader = Data("SQLite format 3\0".utf8) // 16 bytes

    private static let walHeaderSize = 32
    private static let walFrameHeaderSize = 24
    private static let walFrameSize = walFrameHeaderSize + pageSize // 4120 bytes
    private static let walMagicLE: UInt32 = 0x377F_0682
    private static let walMagicBE: UInt32 = 0x377F_0683

    public struct DerivedKeys: Sendable, Equatable {
        public let encKey: Data
        public let macKey: Data
    }

    private final class KeyCacheBox: @unchecked Sendable {
        let lock = NSLock()
        var entries: [Data: DerivedKeys] = [:]
    }
    private static let kdfCache = KeyCacheBox()

    public static func parseRawKey(hex: String) throws -> Data {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 64 else {
            throw WeChatDecryptError.invalidRawKeyFormat
        }
        var bytes = Data(capacity: 32)
        var idx = trimmed.startIndex
        for _ in 0..<32 {
            let next = trimmed.index(idx, offsetBy: 2)
            guard let byte = UInt8(trimmed[idx..<next], radix: 16) else {
                throw WeChatDecryptError.invalidRawKeyFormat
            }
            bytes.append(byte)
            idx = next
        }
        return bytes
    }

    public static func clearKeyCache() {
        kdfCache.lock.lock()
        kdfCache.entries.removeAll()
        kdfCache.lock.unlock()
    }

    /// Derives SQLCipher 4 `(encKey, macKey)` from `rawKey` (32B) and per-DB `salt` (16B)
    /// using PBKDF2-HMAC-SHA512 (256,000 rounds for `encKey`, 2 rounds over `salt ^ 0x3a` for `macKey`).
    public static func deriveKeys(rawKey: Data, salt: Data) throws -> DerivedKeys {
        guard rawKey.count == keySize, salt.count == saltSize else {
            throw WeChatDecryptError.invalidRawKeyFormat
        }
        var cacheKey = Data(capacity: keySize + saltSize)
        cacheKey.append(rawKey)
        cacheKey.append(salt)

        kdfCache.lock.lock()
        if let cached = kdfCache.entries[cacheKey] {
            kdfCache.lock.unlock()
            return cached
        }
        kdfCache.lock.unlock()

        let encKey = try pbkdf2HMACSHA512(password: rawKey, salt: salt, rounds: kdfIterations, length: keySize)
        let macSalt = Data(salt.map { $0 ^ 0x3A })
        let macKey = try pbkdf2HMACSHA512(password: encKey, salt: macSalt, rounds: 2, length: keySize)

        let derived = DerivedKeys(encKey: encKey, macKey: macKey)
        kdfCache.lock.lock()
        kdfCache.entries[cacheKey] = derived
        kdfCache.lock.unlock()
        return derived
    }

    private static func pbkdf2HMACSHA512(password: Data, salt: Data, rounds: UInt32, length: Int) throws -> Data {
        var out = Data(count: length)
        let status: Int32 = password.withUnsafeBytes { passBuf in
            salt.withUnsafeBytes { saltBuf in
                out.withUnsafeMutableBytes { outBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBuf.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passBuf.count,
                        saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        saltBuf.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                        rounds,
                        outBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        length
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw WeChatDecryptError.pbkdf2Failed(status: status)
        }
        return out
    }

    /// Decrypts a single 4096-byte SQLCipher 4 page (0-indexed `pageIndex`), verifying HMAC-SHA512 first.
    public static func decryptPage(
        _ page: Data,
        pageIndex: Int,
        keys: DerivedKeys
    ) throws -> Data {
        guard page.count == pageSize else {
            return page
        }
        if pageIndex > 0 && page.allSatisfy({ $0 == 0 }) {
            return page
        }

        let contentOffset = (pageIndex == 0) ? saltSize : 0
        let ivOffset = pageSize - reserveSize // 4016
        let hmacOffset = pageSize - hmacSize  // 4032

        let cipherSlice = page.subdata(in: contentOffset..<ivOffset)
        let ivSlice = page.subdata(in: ivOffset..<hmacOffset)
        let storedHMAC = page.subdata(in: hmacOffset..<pageSize)

        // Step 1: HMAC-SHA512 over (ciphertext || iv || UInt32(pageIndex + 1).littleEndian)
        var mac = HMAC<SHA512>(key: SymmetricKey(data: keys.macKey))
        mac.update(data: cipherSlice)
        mac.update(data: ivSlice)
        var pageNumLE = UInt32(pageIndex + 1).littleEndian
        withUnsafeBytes(of: &pageNumLE) { mac.update(data: Data($0)) }
        let computedHMAC = Data(mac.finalize())

        guard constantTimeEqual(computedHMAC, storedHMAC) else {
            throw WeChatDecryptError.hmacVerificationFailed(pageIndex: pageIndex)
        }

        // Step 2: AES-256-CBC decryption (NoPadding)
        let plaintext = try aes256CBC(operation: CCOperation(kCCDecrypt), input: cipherSlice, key: keys.encKey, iv: ivSlice, pageIndex: pageIndex)

        // Step 3: Assemble decrypted 4096-byte page
        var output = Data(capacity: pageSize)
        if pageIndex == 0 {
            output.append(sqliteHeader)
        }
        output.append(plaintext)
        output.append(page.subdata(in: ivOffset..<pageSize)) // Preserve 80B reserve bytes
        // Patch WAL journal-mode header bytes (18..19) from (2,2) -> (1,1) so decrypted read-only snapshots
        // never trigger SQLite WAL/SHM recovery probes against missing sidecar files.
        if pageIndex == 0 && output.count >= 20 {
            output[18] = 1
            output[19] = 1
        }
        return output
    }

    /// Standard SQLite WAL cumulative checksum (`walChecksumBytes`), supporting both LE (`0x377F0682`)
    /// and BE (`0x377F0683`) WAL header magic variants.
    public static func walChecksumBytes(
        _ data: Data,
        initial: (UInt32, UInt32),
        bigEndian: Bool
    ) -> (UInt32, UInt32) {
        var s0 = initial.0
        var s1 = initial.1
        let count = data.count - (data.count % 8)
        var offset = 0
        while offset < count {
            let base = data.startIndex + offset
            let w0: UInt32
            let w1: UInt32
            if bigEndian {
                w0 = (UInt32(data[base]) << 24) | (UInt32(data[base + 1]) << 16) | (UInt32(data[base + 2]) << 8) | UInt32(data[base + 3])
                w1 = (UInt32(data[base + 4]) << 24) | (UInt32(data[base + 5]) << 16) | (UInt32(data[base + 6]) << 8) | UInt32(data[base + 7])
            } else {
                w0 = UInt32(data[base]) | (UInt32(data[base + 1]) << 8) | (UInt32(data[base + 2]) << 16) | (UInt32(data[base + 3]) << 24)
                w1 = UInt32(data[base + 4]) | (UInt32(data[base + 5]) << 8) | (UInt32(data[base + 6]) << 16) | (UInt32(data[base + 7]) << 24)
            }
            s0 = s0 &+ w0 &+ s1
            s1 = s1 &+ w1 &+ s0
            offset += 8
        }
        return (s0, s1)
    }

    /// Encrypts a plaintext 4096-byte SQLite page into SQLCipher 4 format (used by unit tests for real round-trip verification).
    public static func encryptPage(
        _ plaintextPage: Data,
        pageIndex: Int,
        salt: Data,
        keys: DerivedKeys,
        iv: Data
    ) throws -> Data {
        guard plaintextPage.count == pageSize, iv.count == ivSize else {
            throw WeChatDecryptError.fileTooSmall
        }
        let contentOffset = (pageIndex == 0) ? saltSize : 0
        let ivOffset = pageSize - reserveSize
        let plainSlice = plaintextPage.subdata(in: contentOffset..<ivOffset)
        let cipherSlice = try aes256CBC(operation: CCOperation(kCCEncrypt), input: plainSlice, key: keys.encKey, iv: iv, pageIndex: pageIndex)

        var mac = HMAC<SHA512>(key: SymmetricKey(data: keys.macKey))
        mac.update(data: cipherSlice)
        mac.update(data: iv)
        var pageNumLE = UInt32(pageIndex + 1).littleEndian
        withUnsafeBytes(of: &pageNumLE) { mac.update(data: Data($0)) }
        let digest = Data(mac.finalize())

        var output = Data(capacity: pageSize)
        if pageIndex == 0 {
            output.append(salt)
        }
        output.append(cipherSlice)
        output.append(iv)
        output.append(digest)
        return output
    }

    /// Reads the 16-byte DB salt from page 0 of an encrypted SQLCipher file (returns `nil` if already plaintext SQLite).
    public static func readDatabaseSalt(from url: URL) throws -> Data? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: saltSize), head.count == saltSize else {
            throw WeChatDecryptError.fileTooSmall
        }
        if head == sqliteHeader {
            return nil
        }
        return head
    }

    /// Full file decryption from `sourceURL` into `destinationURL` atomically via a temporary sibling file.
    @discardableResult
    public static func decryptDatabaseFile(
        sourceURL: URL,
        destinationURL: URL,
        rawKey: Data
    ) throws -> Data {
        let srcHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? srcHandle.close() }

        guard let firstPage = try srcHandle.read(upToCount: pageSize), firstPage.count >= saltSize else {
            throw WeChatDecryptError.fileTooSmall
        }
        if firstPage.prefix(saltSize) == sqliteHeader {
            try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmpURL = destinationURL.appendingPathExtension("tmp-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: sourceURL, to: tmpURL)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
            throw WeChatDecryptError.alreadyPlaintext
        }
        guard firstPage.count == pageSize else {
            throw WeChatDecryptError.fileTooSmall
        }

        let salt = firstPage.prefix(saltSize)
        let keys = try deriveKeys(rawKey: rawKey, salt: Data(salt))

        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmpURL = destinationURL.appendingPathExtension("tmp-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let dstHandle = try FileHandle(forWritingTo: tmpURL)
        var succeeded = false
        defer {
            try? dstHandle.close()
            if !succeeded {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }

        let decryptedFirst = try decryptPage(firstPage, pageIndex: 0, keys: keys)
        try dstHandle.write(contentsOf: decryptedFirst)

        var pageIndex = 1
        while true {
            guard let chunk = try srcHandle.read(upToCount: pageSize), !chunk.isEmpty else {
                break
            }
            if chunk.count == pageSize {
                let decrypted = try decryptPage(chunk, pageIndex: pageIndex, keys: keys)
                try dstHandle.write(contentsOf: decrypted)
            } else {
                // Trailing partial page written verbatim.
                try dstHandle.write(contentsOf: chunk)
            }
            pageIndex += 1
        }
        try dstHandle.synchronize()
        try dstHandle.close()

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
        }
        succeeded = true
        return Data(salt)
    }

    /// Applies committed SQLCipher WAL frames from `walURL` into `decryptedDBURL` atomically via a temporary copy.
    /// Returns the number of committed WAL frames applied.
    @discardableResult
    public static func patchWAL(
        walURL: URL,
        intoDecryptedDB decryptedDBURL: URL,
        dbSalt: Data,
        rawKey: Data
    ) throws -> Int {
        // Always copy WAL bytes into heap memory (NEVER mmap a live SQLite `-wal` file that WeChat can truncate mid-read!).
        let walData = try Data(contentsOf: walURL)
        guard walData.count >= walHeaderSize else { return 0 }

        let magic = readUInt32BE(walData, at: 0)
        guard magic == walMagicLE || magic == walMagicBE else {
            throw WeChatDecryptError.invalidWALHeader
        }
        let isBigEndianChecksum = (magic == walMagicBE)
        let walSalt1 = readUInt32BE(walData, at: 16)
        let walSalt2 = readUInt32BE(walData, at: 20)
        let storedHeaderCksum1 = readUInt32BE(walData, at: 24)
        let storedHeaderCksum2 = readUInt32BE(walData, at: 28)
        let headerCksum = walChecksumBytes(walData.prefix(24), initial: (0, 0), bigEndian: isBigEndianChecksum)
        let enforceChecksums = (headerCksum.0 == storedHeaderCksum1 && headerCksum.1 == storedHeaderCksum2)
        var runningCksum = headerCksum

        let totalFrames = (walData.count - walHeaderSize) / walFrameSize
        guard totalFrames > 0 else { return 0 }

        // Phase 1: locate the last valid committed transaction boundary, breaking immediately on the first invalid frame.
        var lastCommitIndex: Int?
        var lastCommitDBPages: UInt32 = 0
        for idx in 0..<totalFrames {
            let offset = walHeaderSize + idx * walFrameSize
            let pageNumber = readUInt32BE(walData, at: offset)
            let commitSize = readUInt32BE(walData, at: offset + 4)
            let frameSalt1 = readUInt32BE(walData, at: offset + 8)
            let frameSalt2 = readUInt32BE(walData, at: offset + 12)
            let storedCksum1 = readUInt32BE(walData, at: offset + 16)
            let storedCksum2 = readUInt32BE(walData, at: offset + 20)
            guard pageNumber > 0 && pageNumber <= 2_000_000
                && frameSalt1 == walSalt1 && frameSalt2 == walSalt2 else {
                break
            }
            if enforceChecksums {
                let pageOffset = offset + walFrameHeaderSize
                let afterHeader = walChecksumBytes(walData.subdata(in: offset..<(offset + 8)), initial: runningCksum, bigEndian: isBigEndianChecksum)
                let afterPage = walChecksumBytes(walData.subdata(in: pageOffset..<(pageOffset + pageSize)), initial: afterHeader, bigEndian: isBigEndianChecksum)
                guard afterPage.0 == storedCksum1 && afterPage.1 == storedCksum2 else {
                    break
                }
                runningCksum = afterPage
            }
            if commitSize > 0 {
                lastCommitIndex = idx
                lastCommitDBPages = commitSize
            }
        }
        guard let commitBoundary = lastCommitIndex else {
            return 0
        }

        let keys = try deriveKeys(rawKey: rawKey, salt: dbSalt)

        // Phase 2: copy decrypted DB to tmp, apply all valid frames up to `commitBoundary`, truncate if shrunk, then atomically replace.
        let tmpURL = decryptedDBURL.appendingPathExtension("wal-tmp-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: decryptedDBURL, to: tmpURL)
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }

        let handle = try FileHandle(forUpdating: tmpURL)
        var applied = 0
        for idx in 0...commitBoundary {
            let offset = walHeaderSize + idx * walFrameSize
            let pageNumber = readUInt32BE(walData, at: offset)
            let pageOffset = offset + walFrameHeaderSize
            let encryptedPage = walData.subdata(in: pageOffset..<(pageOffset + pageSize))
            if encryptedPage.allSatisfy({ $0 == 0 }) {
                continue
            }
            let pageIndex = Int(pageNumber - 1)
            let decryptedPage = try decryptPage(encryptedPage, pageIndex: pageIndex, keys: keys)
            try handle.seek(toOffset: UInt64(pageIndex) * UInt64(pageSize))
            try handle.write(contentsOf: decryptedPage)
            applied += 1
        }
        if lastCommitDBPages > 0 {
            try handle.truncate(atOffset: UInt64(lastCommitDBPages) * UInt64(pageSize))
        }
        try handle.synchronize()
        try handle.close()

        if applied > 0 {
            _ = try FileManager.default.replaceItemAt(decryptedDBURL, withItemAt: tmpURL)
            succeeded = true
        }
        return applied
    }

    private static func aes256CBC(
        operation: CCOperation,
        input: Data,
        key: Data,
        iv: Data,
        pageIndex: Int
    ) throws -> Data {
        var out = Data(count: input.count)
        var outMoved = 0
        let status: CCCryptorStatus = input.withUnsafeBytes { inBuf in
            key.withUnsafeBytes { keyBuf in
                iv.withUnsafeBytes { ivBuf in
                    out.withUnsafeMutableBytes { outBuf in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0), // NoPadding — exact multiple of 16
                            keyBuf.baseAddress,
                            keyBuf.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            inBuf.count,
                            outBuf.baseAddress,
                            outBuf.count,
                            &outMoved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, outMoved == input.count else {
            throw WeChatDecryptError.aesDecryptFailed(pageIndex: pageIndex, status: status)
        }
        return out
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) {
            diff |= (x ^ y)
        }
        return diff == 0
    }
}
