import Foundation
import Security

public enum KeychainService {
    private static let serviceName = "com.dealradar.macos.apikeys"
    private static let airlineCredentialServiceName = "com.dealradar.airline.credentials"
    private static let weChatConfigServiceName = "com.dealradar.wechat.config"
    private static let weChatConfigAccountKey = "singleton"

    // MARK: - WeChat Decryption Keys & Monitored Targets (Device-Local Keychain + Explicit CloudKit E2EE Mirror)

    public enum WeChatKeychainLoadResult: Sendable {
        case loaded(WeChatSyncConfig)
        case notFound
        case failed(OSStatus)
    }

    public static func saveWeChatConfig(_ config: WeChatSyncConfig) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(config)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: weChatConfigServiceName,
            kSecAttrAccount as String: weChatConfigAccountKey
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Failed to save WeChat config to Keychain (OSStatus \(status))."
            ])
        }
    }

    public static func loadWeChatConfigResult() -> WeChatKeychainLoadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: weChatConfigServiceName,
            kSecAttrAccount as String: weChatConfigAccountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess, let data = result as? Data else {
            return .failed(status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(WeChatSyncConfig.self, from: data) else {
            return .failed(errSecDecode)
        }
        return .loaded(decoded)
    }

    public static func loadWeChatConfig() -> WeChatSyncConfig? {
        if case .loaded(let config) = loadWeChatConfigResult() {
            return config
        }
        return nil
    }

    public static func deleteWeChatConfig() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: weChatConfigServiceName,
            kSecAttrAccount as String: weChatConfigAccountKey
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Airline API Session Credentials (Strictly Device-Local Keychain)

    public static func saveAirlineCredential(_ credential: AirlineAuthSessionCredential, for issuerName: String) throws {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(credential)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName,
            kSecAttrAccount as String: canonical
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Failed to save airline credential to Keychain (OSStatus \(status))."
            ])
        }
    }

    public static func loadAirlineCredential(for issuerName: String) -> AirlineAuthSessionCredential? {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName,
            kSecAttrAccount as String: canonical,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AirlineAuthSessionCredential.self, from: data)
    }

    public static func deleteAirlineCredential(for issuerName: String) {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName,
            kSecAttrAccount as String: canonical
        ]
        SecItemDelete(query as CFDictionary)
    }

    public static func deleteAllAirlineCredentials() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Cloud AI API Keys

    public static func saveAPIKey(_ key: String, for provider: CloudAPIProvider) throws {
        let account = provider.rawValue
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteAPIKey(for: provider)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Failed to save API key to Keychain (OSStatus \(status))."
            ])
        }
    }

    public static func loadAPIKey(for provider: CloudAPIProvider) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }

    public static func deleteAPIKey(for provider: CloudAPIProvider) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
    }
}
