import Foundation

/// Resolves Cloud/LAN API keys from Keychain or CLI environment plans.
/// Lives in `DealRadarCore` (next to `KeychainService`) so `DealRadarAI` stays 100% free of Keychain and `setenv`.
public enum CloudAPIKeyResolver {
    public struct CLICloudAPIKeyPlan: Equatable, Sendable {
        public let shouldSetSkipKeychainLAN: Bool
        public let resolvedAPIKeyToCache: String?
        public let errorMessage: String?

        public init(
            shouldSetSkipKeychainLAN: Bool,
            resolvedAPIKeyToCache: String?,
            errorMessage: String?
        ) {
            self.shouldSetSkipKeychainLAN = shouldSetSkipKeychainLAN
            self.resolvedAPIKeyToCache = resolvedAPIKeyToCache
            self.errorMessage = errorMessage
        }
    }

    /// Plans how CLI tools (`DealRadarEval`, `DealRadarOps`) resolve Cloud/LAN API keys before running
    /// batch/concurrent loops. Defaults local/LAN OpenAI-compatible endpoints to skip macOS Login Keychain
    /// (since SwiftPM CLI binaries are ad-hoc signed and have a different code identity from `DealRadar.app`),
    /// and pre-resolves public cloud Keychain items at most once to prevent repeated password prompts.
    public static func prepareCLICloudAPIKeyPlan(
        settings: AppSettings,
        cliAPIKey: String? = nil,
        isOfflineReplay: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> CLICloudAPIKeyPlan {
        guard settings.aiEngineMode == .cloudAPI, !isOfflineReplay else {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        if let trimmedCLI = cliAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedCLI.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: trimmedCLI, errorMessage: nil)
        }

        if let existingEnvKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existingEnvKey.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        var effectiveEnv = environment
        let shouldSetSkipLAN = (environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == nil)
        if shouldSetSkipLAN {
            effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] = "1"
        }

        let isLANOpenAICompat = settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint
        if isLANOpenAICompat && effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        let loaded = resolveCloudAPIKey(
            for: settings,
            environment: effectiveEnv,
            keychainLoader: keychainLoader
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if loaded.isEmpty && !isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: "Missing API key for cloud provider '\(settings.cloudProvider.rawValue)'. Pass --api-key <key> or set DEALRADAR_API_KEY (or save it in Keychain)."
            )
        }

        if loaded.isEmpty && isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: true,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        return CLICloudAPIKeyPlan(
            shouldSetSkipKeychainLAN: shouldSetSkipLAN,
            resolvedAPIKeyToCache: loaded,
            errorMessage: nil
        )
    }

    /// Applies a `CLICloudAPIKeyPlan` to the current process environment (must be called before spawning workers).
    public static func applyCLICloudAPIKeyPlan(_ plan: CLICloudAPIKeyPlan) {
        if plan.shouldSetSkipKeychainLAN {
            setenv("DEALRADAR_SKIP_KEYCHAIN_LAN", "1", 1)
        }
        if let cachedKey = plan.resolvedAPIKeyToCache {
            setenv("DEALRADAR_API_KEY", cachedKey, 1)
        }
    }

    public static func resolveCloudAPIKey(
        for settings: AppSettings,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> String {
        if let explicitKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitKey.isEmpty {
            return explicitKey
        }
        if settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint,
           environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return (environment["DEALRADAR_LAN_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return keychainLoader(settings.cloudProvider)
    }

    /// Builds a thread-safe `apiKeyResolver` closure suitable for injecting into `OfferIntelligenceEngine`.
    public static func makeKeychainAwareResolver(
        environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }
    ) -> @Sendable (AppSettings) -> String {
        { settings in
            resolveCloudAPIKey(for: settings, environment: environment())
        }
    }
}
