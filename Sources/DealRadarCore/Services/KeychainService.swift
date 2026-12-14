import Foundation
import os
import Security

/// Thread-safe in-process cache backing `KeychainService` so hot paths (batch AI scanning,
/// periodic mileage refreshes, repeated UI queries) avoid redundant macOS/iOS Keychain IPC.
///
/// Only definitive outcomes (`.hit` and `.notFound`) are cached; transient errors such as
/// `errSecInteractionNotAllowed` (locked device) are intentionally never cached so subsequent
/// reads can recover once the Keychain is unlocked.
final class KeychainMemoryCache: Sendable {
    enum FetchOutcome<Value: Sendable>: Sendable {
        case hit(Value)
        case notFound
        case transientError
    }

    private struct Storage: Sendable {
        var apiKeys: [CloudAPIProvider: String] = [:]
        var airlineCredentials: [String: AirlineAuthSessionCredential?] = [:]
        var weChatConfig: KeychainService.WeChatKeychainLoadResult?
        var webDAVSecrets: [String: String] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    func loadAPIKey(
        for provider: CloudAPIProvider,
        fetch: () -> FetchOutcome<String>
    ) -> String {
        if let cached = lock.withLock({ $0.apiKeys[provider] }) {
            return cached
        }
        switch fetch() {
        case .hit(let key):
            lock.withLock { $0.apiKeys[provider] = key }
            return key
        case .notFound:
            lock.withLock { $0.apiKeys[provider] = "" }
            return ""
        case .transientError:
            return ""
        }
    }

    func storeAPIKey(_ key: String, for provider: CloudAPIProvider) {
        lock.withLock { $0.apiKeys[provider] = key }
    }

    func loadAirlineCredential(
        for canonicalIssuer: String,
        fetch: () -> FetchOutcome<AirlineAuthSessionCredential>
    ) -> AirlineAuthSessionCredential? {
        if let cachedEntry = lock.withLock({ $0.airlineCredentials[canonicalIssuer] }) {
            return cachedEntry
        }
        switch fetch() {
        case .hit(let credential):
            lock.withLock { $0.airlineCredentials[canonicalIssuer] = .some(credential) }
            return credential
        case .notFound:
            lock.withLock { $0.airlineCredentials[canonicalIssuer] = .some(nil) }
            return nil
        case .transientError:
            return nil
        }
    }

    func storeAirlineCredential(_ credential: AirlineAuthSessionCredential?, for canonicalIssuer: String) {
        lock.withLock { $0.airlineCredentials[canonicalIssuer] = .some(credential) }
    }

    func removeAllAirlineCredentials() {
        lock.withLock { $0.airlineCredentials.removeAll() }
    }

    func loadWeChatConfig(
        fetch: () -> KeychainService.WeChatKeychainLoadResult
    ) -> KeychainService.WeChatKeychainLoadResult {
        if let cached = lock.withLock({ $0.weChatConfig }) {
            return cached
        }
        let fetched = fetch()
        switch fetched {
        case .loaded, .notFound:
            lock.withLock { $0.weChatConfig = fetched }
        case .failed:
            // Never cache locked/failed Keychain results so CloudKit upload safety and unlock recovery stay intact.
            break
        }
        return fetched
    }

    func storeWeChatConfig(_ result: KeychainService.WeChatKeychainLoadResult) {
        lock.withLock { $0.weChatConfig = result }
    }

    func loadWebDAVSecret(
        account: String,
        fetch: () -> FetchOutcome<String>
    ) -> String {
        if let cached = lock.withLock({ $0.webDAVSecrets[account] }) {
            return cached
        }
        switch fetch() {
        case .hit(let val):
            lock.withLock { $0.webDAVSecrets[account] = val }
            return val
        case .notFound:
            lock.withLock { $0.webDAVSecrets[account] = "" }
            return ""
        case .transientError:
            return ""
        }
    }

    func storeWebDAVSecret(_ value: String, account: String) {
        lock.withLock { $0.webDAVSecrets[account] = value }
    }

    func clearAll() {
        lock.withLock { $0 = Storage() }
    }
}

public enum KeychainService {
    private static let serviceName = "com.dealradar.macos.apikeys"
    private static let airlineCredentialServiceName = "com.dealradar.airline.credentials"
    private static let weChatConfigServiceName = "com.dealradar.wechat.config"
    private static let weChatConfigAccountKey = "singleton"
    private static let webDAVServiceName = "com.dealradar.sync.webdav"
    private static let webDAVPasswordAccount = "password"
    private static let webDAVPassphraseAccount = "e2ee_passphrase"
    private static let cache = KeychainMemoryCache()

    /// Clears all in-process cached Keychain entries (useful if credentials are modified externally).
    public static func invalidateCache() {
        cache.clearAll()
    }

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
        cache.storeWeChatConfig(.loaded(config))
    }

    public static func loadWeChatConfigResult() -> WeChatKeychainLoadResult {
        cache.loadWeChatConfig {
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
        cache.storeWeChatConfig(.notFound)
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
        cache.storeAirlineCredential(credential, for: canonical)
    }

    public static func loadAirlineCredential(for issuerName: String) -> AirlineAuthSessionCredential? {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return cache.loadAirlineCredential(for: canonical) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: airlineCredentialServiceName,
                kSecAttrAccount as String: canonical,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return .notFound
            }
            guard status == errSecSuccess, let data = result as? Data else {
                return .transientError
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let decoded = try? decoder.decode(AirlineAuthSessionCredential.self, from: data) else {
                return .notFound
            }
            return .hit(decoded)
        }
    }

    public static func deleteAirlineCredential(for issuerName: String) {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName,
            kSecAttrAccount as String: canonical
        ]
        SecItemDelete(query as CFDictionary)
        cache.storeAirlineCredential(nil, for: canonical)
    }

    public static func deleteAllAirlineCredentials() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: airlineCredentialServiceName
        ]
        SecItemDelete(query as CFDictionary)
        cache.removeAllAirlineCredentials()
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
        cache.storeAPIKey(trimmed, for: provider)
    }

    public static func loadAPIKey(for provider: CloudAPIProvider) -> String {
        cache.loadAPIKey(for: provider) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: provider.rawValue,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return .notFound
            }
            guard status == errSecSuccess,
                  let data = result as? Data,
                  let key = String(data: data, encoding: .utf8) else {
                return .transientError
            }
            return .hit(key)
        }
    }

    public static func deleteAPIKey(for provider: CloudAPIProvider) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
        cache.storeAPIKey("", for: provider)
    }

    // MARK: - WebDAV Sync Credentials & E2EE Passphrase

    public static func saveWebDAVPassword(_ password: String) throws {
        try saveWebDAVSecret(password, account: webDAVPasswordAccount)
    }

    public static func loadWebDAVPassword() -> String {
        loadWebDAVSecret(account: webDAVPasswordAccount)
    }

    public static func saveWebDAVPassphrase(_ passphrase: String) throws {
        try saveWebDAVSecret(passphrase, account: webDAVPassphraseAccount)
    }

    public static func loadWebDAVPassphrase() -> String {
        loadWebDAVSecret(account: webDAVPassphraseAccount)
    }

    private static func saveWebDAVSecret(_ value: String, account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: webDAVServiceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        if trimmed.isEmpty {
            cache.storeWebDAVSecret("", account: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "保存 WebDAV 凭据至钥匙串失败 (OSStatus \(status))"
            ])
        }
        cache.storeWebDAVSecret(trimmed, account: account)
    }

    private static func loadWebDAVSecret(account: String) -> String {
        cache.loadWebDAVSecret(account: account) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: webDAVServiceName,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return .notFound
            }
            guard status == errSecSuccess,
                  let data = result as? Data,
                  let str = String(data: data, encoding: .utf8) else {
                return .transientError
            }
            return .hit(str)
        }
    }
}
