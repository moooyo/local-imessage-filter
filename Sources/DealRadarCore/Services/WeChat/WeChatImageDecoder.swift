import CommonCrypto
import CryptoKit
import Foundation

/// Decodes WeChat `.dat` encrypted images (legacy XOR V3, WeChat 4.x V1 & V2 AES-128-ECB + XOR)
/// and unpacks WXGF containers (fast embedded JPG/PNG path) for Vision OCR & AI analysis.
public enum WeChatImageDecoder {
    public static let v1Magic: [UInt8] = [0x07, 0x08, 0x56, 0x31, 0x08, 0x07] // \x07\x08V1\x08\x07
    public static let v2Magic: [UInt8] = [0x07, 0x08, 0x56, 0x32, 0x08, 0x07] // \x07\x08V2\x08\x07
    public static let v1AESKey = Data("cfcd208495d565ef".utf8) // 16 ASCII bytes
    public static let defaultXorKey: UInt8 = 0x37

    public enum DecodedImageFormat: String, Sendable {
        case jpg, png, gif, webp, tiff, bmp, wxgf, unknown

        public var fileExtension: String {
            switch self {
            case .jpg: "jpg"
            case .png: "png"
            case .gif: "gif"
            case .webp: "webp"
            case .tiff: "tiff"
            case .bmp: "bmp"
            case .wxgf: "wxgf"
            case .unknown: "bin"
            }
        }
    }

    public struct DecodedImage: Sendable {
        public let data: Data
        public let format: DecodedImageFormat
    }

    /// Normalizes a user-supplied V2 image AES-128 key into 16 raw bytes.
    /// Accepts either 16 ASCII characters (matching `wx-cli --v2-key`, e.g. MD5 hex prefix)
    /// OR 32 hexadecimal characters (matching `wx-cli keys.toml image_aes_key`).
    public static func parseV2AESKey(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count == 16, let ascii = trimmed.data(using: .utf8), ascii.count == 16 {
            return ascii
        }
        if trimmed.count == 32, trimmed.allSatisfy(\.isHexDigit) {
            var bytes = Data(capacity: 16)
            var idx = trimmed.startIndex
            for _ in 0..<16 {
                let next = trimmed.index(idx, offsetBy: 2)
                guard let byte = UInt8(trimmed[idx..<next], radix: 16) else { return nil }
                bytes.append(byte)
                idx = next
            }
            return bytes
        }
        return nil
    }

    public static func parseXorKey(_ raw: String) -> UInt8? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        guard !trimmed.isEmpty, trimmed.count <= 2 else { return nil }
        return UInt8(trimmed, radix: 16)
    }

    /// Derives the V2 16-byte AES-128 key automatically from `MD5("\(uin)\(baseWxid)").prefix(16)` (UTF-8 ASCII bytes).
    public static func deriveV2AESKey(uin: String, baseWxid: String) -> Data {
        let digest = Insecure.MD5.hash(data: Data("\(uin)\(baseWxid)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return Data(hex.prefix(16).utf8)
    }

    /// Attempts to read `last_uin` from sibling WeChat `app_data/radium/ilink/*/kvcomm/config.ini`
    /// when the user did not manually enter a V2 image key.
    public static func discoverAutoV2AESKey(accountDirectoryURL: URL, baseWxid: String) -> Data? {
        let xwechatRoot = accountDirectoryURL.deletingLastPathComponent()
        let documentsDir = xwechatRoot.deletingLastPathComponent()
        let ilinkDir = documentsDir.appendingPathComponent("app_data/radium/ilink", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: ilinkDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let dirName = accountDirectoryURL.lastPathComponent
        let suffix: String? = {
            guard let under = dirName.lastIndex(of: "_") else { return nil }
            let tail = String(dirName[dirName.index(after: under)...])
            return tail.count == 4 ? tail.lowercased() : nil
        }()

        // Prefer ilink hash directory starting with the account's 4-char suffix.
        let ordered = entries.sorted { lhs, rhs in
            if let suffix {
                let lMatch = lhs.lastPathComponent.lowercased().hasPrefix(suffix)
                let rMatch = rhs.lastPathComponent.lowercased().hasPrefix(suffix)
                if lMatch != rMatch { return lMatch }
            }
            return lhs.lastPathComponent < rhs.lastPathComponent
        }

        for dir in ordered {
            let iniURL = dir.appendingPathComponent("kvcomm/config.ini")
            guard let text = try? String(contentsOf: iniURL, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("last_uin=") else { continue }
                let b64 = String(trimmed.dropFirst("last_uin=".count)).trimmingCharacters(in: .whitespaces)
                if let decodedData = Data(base64Encoded: b64),
                   let uin = String(data: decodedData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !uin.isEmpty, uin.allSatisfy(\.isNumber) {
                    return deriveV2AESKey(uin: uin, baseWxid: baseWxid)
                }
            }
        }
        return nil
    }

    /// Votes on the trailing 2 JPEG EOI bytes (`FF D9`) across `*_t.dat` thumbnails to detect the account's 1-byte XOR key.
    /// Returns `nil` when no JPEG thumbnails were available so callers don't cache a fallback default as verified.
    public static func detectXorKey(in directory: URL) -> UInt8? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var votes: [UInt8: Int] = [:]
        var inspected = 0
        var visitedEntries = 0
        for case let fileURL as URL in enumerator {
            visitedEntries += 1
            if visitedEntries > 200 { break }
            guard fileURL.lastPathComponent.hasSuffix("_t.dat") else { continue }
            guard let data = try? Data(contentsOf: fileURL), data.count >= 16 else { continue }
            let secondLast = data[data.count - 2]
            let last = data[data.count - 1]
            let candidate = secondLast ^ 0xFF
            if (last ^ 0xD9) == candidate {
                votes[candidate, default: 0] += 1
            }
            inspected += 1
            if inspected >= 40 { break }
        }
        return votes.max(by: { $0.value < $1.value })?.key
    }

    /// Locates the highest-resolution `.dat` file on disk for `(talker, md5)` inside `msg/attach/<md5(talker)>/*/Img/`.
    /// Priority: `<md5>_h.dat` (HD) > `<md5>.dat` (standard) > `<md5>_t.dat` (thumbnail).
    public static func resolveImageFile(accountDirectoryURL: URL, talker: String, md5: String) -> URL? {
        let normalizedMD5 = md5.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedMD5.count == 32 else { return nil }
        let talkerHash = md5Hex(talker)
        let attachBase = accountDirectoryURL
            .appendingPathComponent("msg/attach", isDirectory: true)
            .appendingPathComponent(talkerHash, isDirectory: true)
        guard let monthDirs = try? FileManager.default.contentsOfDirectory(
            at: attachBase,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var hdCandidate: URL?
        var stdCandidate: URL?
        var fallbackCandidate: URL?

        for monthDir in monthDirs.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let imgDir = monthDir.appendingPathComponent("Img", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: imgDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for file in files {
                let name = file.lastPathComponent.lowercased()
                guard name.hasPrefix(normalizedMD5), name.hasSuffix(".dat") else { continue }
                if name == "\(normalizedMD5)_h.dat" {
                    hdCandidate = file
                    break
                } else if name == "\(normalizedMD5).dat" {
                    stdCandidate = stdCandidate ?? file
                } else if fallbackCandidate == nil {
                    fallbackCandidate = file
                }
            }
            if hdCandidate != nil { break }
        }
        return hdCandidate ?? stdCandidate ?? fallbackCandidate
    }

    /// Decrypts a `.dat` payload (V1, V2, or legacy pure-XOR) and unpacks embedded JPG/PNG from WXGF when present.
    public static func decodeDat(
        _ data: Data,
        v2AESKey: Data? = nil,
        xorKey: UInt8 = defaultXorKey
    ) -> DecodedImage? {
        guard data.count >= 6 else { return nil }

        // Already a plain standard image?
        let plainFormat = detectImageFormat(data)
        if plainFormat != .unknown && plainFormat != .wxgf {
            return DecodedImage(data: data, format: plainFormat)
        }

        let head6 = Array(data.prefix(6))
        let decrypted: Data?
        if head6 == v1Magic {
            decrypted = decodeV1V2(data, aesKey: v1AESKey, xorKey: xorKey)
        } else if head6 == v2Magic {
            guard let v2AESKey, v2AESKey.count == 16 else { return nil }
            decrypted = decodeV1V2(data, aesKey: v2AESKey, xorKey: xorKey)
        } else {
            decrypted = decodePureXor(data)
        }

        guard let rawImage = decrypted, !rawImage.isEmpty else { return nil }
        let format = detectImageFormat(rawImage)
        if format == .wxgf {
            if let unpacked = unpackEmbeddedStandardImageFromWXGF(rawImage) {
                return unpacked
            }
            return DecodedImage(data: rawImage, format: .wxgf)
        }
        guard format != .unknown else { return nil }
        return DecodedImage(data: rawImage, format: format)
    }

    private static func decodeV1V2(_ data: Data, aesKey: Data, xorKey: UInt8) -> Data? {
        guard data.count > 15 else { return nil }
        let aesSize = Int(readUInt32LE(data, at: 6))
        let xorSize = Int(readUInt32LE(data, at: 10))
        let payload = data.subdata(in: 15..<data.count)

        var output = Data(capacity: payload.count)

        // 1. AES-128-ECB section (always adds a 16-byte PKCS7 padding block).
        let alignedAESSize = aesSize > 0 ? (aesSize / 16 + 1) * 16 : 0
        let safeXorSize = max(0, xorSize)
        guard alignedAESSize + safeXorSize <= payload.count else { return nil }

        if aesSize > 0 {
            let cipherSlice = payload.subdata(in: 0..<alignedAESSize)
            guard let decryptedAES = aes128ECBDecryptPKCS7(cipherSlice, key: aesKey) else {
                return nil
            }
            output.append(decryptedAES.prefix(aesSize))
        }

        // 2. Unencrypted middle section.
        let rawStart = alignedAESSize
        let rawEnd = payload.count - safeXorSize
        if rawStart < rawEnd {
            output.append(payload.subdata(in: rawStart..<rawEnd))
        }

        // 3. XOR tail section.
        if safeXorSize > 0 {
            var xored = Data(capacity: safeXorSize)
            for idx in rawEnd..<payload.count {
                xored.append(payload[idx] ^ xorKey)
            }
            output.append(xored)
        }
        return output
    }

    private static func decodePureXor(_ data: Data) -> Data? {
        guard data.count >= 4 else { return nil }
        let magics: [[UInt8]] = [
            [0x77, 0x78, 0x67, 0x66], // wxgf
            [0x89, 0x50, 0x4E, 0x47], // png
            [0x47, 0x49, 0x46, 0x38], // gif
            [0x49, 0x49, 0x2A, 0x00], // tiff
            [0x52, 0x49, 0x46, 0x46], // webp (RIFF)
            [0xFF, 0xD8, 0xFF]        // jpg
        ]
        for magic in magics {
            let key = data[0] ^ magic[0]
            var matches = true
            for i in 1..<magic.count {
                if (data[i] ^ key) != magic[i] {
                    matches = false
                    break
                }
            }
            if matches {
                var out = Data(count: data.count)
                for i in 0..<data.count {
                    out[i] = data[i] ^ key
                }
                if magic == [0x52, 0x49, 0x46, 0x46] {
                    guard out.count >= 12, out.subdata(in: 8..<12) == Data("WEBP".utf8) else { continue }
                }
                return out
            }
        }
        return nil
    }

    /// Scans the header region of a WXGF container for embedded JPEG (`FF D8 FF`) or PNG (`89 50 4E 47`) payloads.
    public static func unpackEmbeddedStandardImageFromWXGF(_ data: Data) -> DecodedImage? {
        let limit = min(data.count, 4096)
        guard limit > 8 else { return nil }
        let bytes = [UInt8](data.prefix(limit))
        for i in 4..<(limit - 4) {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD8 && bytes[i + 2] == 0xFF {
                return DecodedImage(data: data.subdata(in: i..<data.count), format: .jpg)
            }
            if bytes[i] == 0x89 && bytes[i + 1] == 0x50 && bytes[i + 2] == 0x4E && bytes[i + 3] == 0x47 {
                return DecodedImage(data: data.subdata(in: i..<data.count), format: .png)
            }
        }
        return nil
    }

    public static func detectImageFormat(_ data: Data) -> DecodedImageFormat {
        guard data.count >= 4 else { return .unknown }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return .jpg }
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return .png }
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return .gif }
        if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46,
           data.count >= 12, data.subdata(in: 8..<12) == Data("WEBP".utf8) { return .webp }
        if b0 == 0x49 && b1 == 0x49 && b2 == 0x2A && b3 == 0x00 { return .tiff }
        if b0 == 0x42 && b1 == 0x4D { return .bmp }
        if b0 == 0x77 && b1 == 0x78 && b2 == 0x67 && b3 == 0x66 { return .wxgf }
        return .unknown
    }

    private static func aes128ECBDecryptPKCS7(_ input: Data, key: Data) -> Data? {
        guard !input.isEmpty, input.count % 16 == 0, key.count == 16 else { return nil }
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var outMoved = 0
        let status: CCCryptorStatus = input.withUnsafeBytes { inBuf in
            key.withUnsafeBytes { keyBuf in
                out.withUnsafeMutableBytes { outBuf in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyBuf.baseAddress,
                        keyBuf.count,
                        nil,
                        inBuf.baseAddress,
                        inBuf.count,
                        outBuf.baseAddress,
                        outBuf.count,
                        &outMoved
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outMoved
        return out
    }

    /// Helper used by tests to build valid V1/V2 `.dat` binary fixtures.
    public static func encodeTestV2Dat(
        plaintext: Data,
        aesKey: Data,
        xorKey: UInt8,
        aesPlainSize: Int = 64,
        xorTailSize: Int = 16
    ) -> Data? {
        guard aesKey.count == 16 else { return nil }
        let actualAESSize = min(aesPlainSize, plaintext.count)
        let remainingAfterAES = plaintext.count - actualAESSize
        let actualXorSize = min(xorTailSize, remainingAfterAES)
        let rawSize = remainingAfterAES - actualXorSize

        let aesPlain = plaintext.subdata(in: 0..<actualAESSize)
        var encryptedAES = Data(count: actualAESSize + kCCBlockSizeAES128)
        var outMoved = 0
        let status: CCCryptorStatus = aesPlain.withUnsafeBytes { inBuf in
            aesKey.withUnsafeBytes { keyBuf in
                encryptedAES.withUnsafeMutableBytes { outBuf in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyBuf.baseAddress,
                        keyBuf.count,
                        nil,
                        inBuf.baseAddress,
                        inBuf.count,
                        outBuf.baseAddress,
                        outBuf.count,
                        &outMoved
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        encryptedAES.count = outMoved

        var out = Data()
        out.append(contentsOf: v2Magic)
        var aesLE = UInt32(actualAESSize).littleEndian
        var xorLE = UInt32(actualXorSize).littleEndian
        withUnsafeBytes(of: &aesLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &xorLE) { out.append(contentsOf: $0) }
        out.append(0x00)
        out.append(encryptedAES)
        if rawSize > 0 {
            out.append(plaintext.subdata(in: actualAESSize..<(actualAESSize + rawSize)))
        }
        if actualXorSize > 0 {
            for b in plaintext.subdata(in: (actualAESSize + rawSize)..<plaintext.count) {
                out.append(b ^ xorKey)
            }
        }
        return out
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 8
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 16
        let b3 = UInt32(data[data.startIndex + offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    public static func md5Hex(_ string: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
