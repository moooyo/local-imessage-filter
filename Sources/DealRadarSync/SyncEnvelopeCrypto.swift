import CommonCrypto
import CryptoKit
import Foundation

public enum WebDAVSyncError: LocalizedError, Sendable {
    case invalidBaseURL(String)
    case missingCredentials
    case authenticationFailed
    case permissionDenied
    case httpError(statusCode: Int, message: String)
    case remoteEncryptedMissingPassphrase
    case passphraseMismatch
    case corruptedEncryptedPayload
    case remotePlaintextConflictWithPassphrase

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let raw):
            return "WebDAV 地址无效：\(raw.isEmpty ? "请填写完整 URL（如 https://nas.local:5006/DealRadarSync）" : raw)"
        case .missingCredentials:
            return "请先填写 WebDAV 地址与账号信息"
        case .authenticationFailed:
            return "WebDAV 认证失败（401），请检查用户名和密码"
        case .permissionDenied:
            return "WebDAV 权限不足（403），请确认该账号对目标目录有读写权限"
        case .httpError(let status, let message):
            return "WebDAV 请求失败（HTTP \(status)）：\(message)"
        case .remoteEncryptedMissingPassphrase:
            return "远端目录已启用端到端加密，请先填写同步加密口令"
        case .passphraseMismatch:
            return "同步加密口令不匹配，请确认两端填写了相同的端到端加密口令"
        case .corruptedEncryptedPayload:
            return "密文数据校验失败，文件可能已损坏或被篡改"
        case .remotePlaintextConflictWithPassphrase:
            return "远端目录当前为明文同步数据，请先清空远端目录再启用端到端加密（或留空加密口令）"
        }
    }
}

/// Device-local AES-256-GCM envelope encryption using PBKDF2-HMAC-SHA256 master key derivation.
/// All payloads leave the device as authenticated ciphertext (`DRENC1` + nonce + ciphertext + GCM tag).
public enum SyncEnvelopeCrypto {
    public static let vaultFilename = "vault.json"
    private static let magic = Data("DRENC1".utf8)
    private static let verifierPlaintext = Data("dealradar-e2ee-vault-v1".utf8)
    public static let defaultIterations: Int = 210_000

    public struct VaultHeader: Codable, Equatable, Sendable {
        public let version: Int
        public let kdf: String
        public let iterations: Int
        public let saltBase64: String
        public let verifierBase64: String

        public init(version: Int = 1, kdf: String = "pbkdf2-hmac-sha256", iterations: Int, saltBase64: String, verifierBase64: String) {
            self.version = version
            self.kdf = kdf
            self.iterations = iterations
            self.saltBase64 = saltBase64
            self.verifierBase64 = verifierBase64
        }
    }

    public static func makeVaultHeader(
        passphrase: String,
        iterations: Int = defaultIterations
    ) throws -> (header: VaultHeader, key: SymmetricKey) {
        var saltBytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Failed to generate cryptographic salt"
            ])
        }
        let salt = Data(saltBytes)
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let verifier = try encrypt(verifierPlaintext, using: key)
        let header = VaultHeader(
            version: 1,
            kdf: "pbkdf2-hmac-sha256",
            iterations: iterations,
            saltBase64: salt.base64EncodedString(),
            verifierBase64: verifier.base64EncodedString()
        )
        return (header, key)
    }

    public static func unlockVault(
        header: VaultHeader,
        passphrase: String
    ) throws -> SymmetricKey {
        guard header.version == 1,
              header.iterations >= 10_000,
              let salt = Data(base64Encoded: header.saltBase64),
              salt.count >= 16,
              let verifierData = Data(base64Encoded: header.verifierBase64) else {
            throw WebDAVSyncError.corruptedEncryptedPayload
        }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: header.iterations)
        do {
            let decoded = try decrypt(verifierData, using: key)
            guard decoded == verifierPlaintext else {
                throw WebDAVSyncError.passphraseMismatch
            }
            return key
        } catch WebDAVSyncError.corruptedEncryptedPayload {
            throw WebDAVSyncError.passphraseMismatch
        } catch is CryptoKitError {
            throw WebDAVSyncError.passphraseMismatch
        }
    }

    public static func deriveKey(
        passphrase: String,
        salt: Data,
        iterations: Int = defaultIterations
    ) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuf in
            salt.withUnsafeBytes { saltBuf in
                passwordData.withUnsafeBytes { pwdBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwdBuf.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBuf.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(max(10_000, iterations)),
                        derivedBuf.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw NSError(domain: "DealRadar.Crypto", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "PBKDF2 key derivation failed (\(status))"
            ])
        }
        return SymmetricKey(data: Data(derived))
    }

    public static func encrypt(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw WebDAVSyncError.corruptedEncryptedPayload
        }
        var output = Data(capacity: magic.count + combined.count)
        output.append(magic)
        output.append(combined)
        return output
    }

    public static func decrypt(_ payload: Data, using key: SymmetricKey) throws -> Data {
        guard payload.count > magic.count + 28,
              payload.prefix(magic.count) == magic else {
            throw WebDAVSyncError.corruptedEncryptedPayload
        }
        let combined = payload.dropFirst(magic.count)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }
}
