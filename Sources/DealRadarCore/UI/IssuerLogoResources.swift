import Foundation
import os

/// Resolves bundled issuer PNG logo resources from `DealRadarCore`'s `Bundle.module`.
/// Maps canonical `IssuerRegistry` keys to bundled asset filenames under `IssuerLogos/`.
public enum IssuerLogoResources {
    private static let fileKeyOverrides: [String: String] = [
        "bocom": "bankcomm",
        "pab": "pingan",
        "scb": "sc",
    ]

    /// Enumerates all bundled PNG assets once at process startup so `imageURL(for:)` is O(1)
    /// with zero per-render `CFBundle` filesystem probes (including negative misses).
    private static let bundledURLsByKey: [String: URL] = {
        var map: [String: URL] = [:]
        let subURLs = Bundle.module.urls(forResourcesWithExtension: "png", subdirectory: "IssuerLogos") ?? []
        for url in subURLs {
            let key = url.deletingPathExtension().lastPathComponent.lowercased()
            if map[key] == nil { map[key] = url }
        }
        let rootURLs = Bundle.module.urls(forResourcesWithExtension: "png", subdirectory: nil) ?? []
        for url in rootURLs {
            let key = url.deletingPathExtension().lastPathComponent.lowercased()
            if map[key] == nil { map[key] = url }
        }
        return map
    }()

    private static let resolvedURLCache = OSAllocatedUnfairLock<[String: URL?]>(initialState: [:])

    /// Maps any raw issuer name, alias, or canonical key to its expected PNG asset base name.
    public static func assetFileKey(for rawIssuerOrKey: String) -> String? {
        let trimmed = rawIssuerOrKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let canonical = IssuerRegistry.canonicalKey(for: trimmed)
        guard !canonical.isEmpty else { return nil }
        return fileKeyOverrides[canonical] ?? canonical
    }

    /// Returns the bundled PNG `URL` for an issuer name, alias, or canonical key, or `nil`
    /// when no logo asset is bundled (e.g., `alipayhk` or custom manual issuers).
    public static func imageURL(for rawIssuerOrKey: String) -> URL? {
        if let cached = resolvedURLCache.withLock({ $0[rawIssuerOrKey] }) {
            return cached
        }
        let resolved: URL?
        if let fileKey = assetFileKey(for: rawIssuerOrKey) {
            resolved = bundledURLsByKey[fileKey.lowercased()]
        } else {
            resolved = nil
        }
        resolvedURLCache.withLock { cache in
            if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
            cache[rawIssuerOrKey] = resolved
        }
        return resolved
    }
}
