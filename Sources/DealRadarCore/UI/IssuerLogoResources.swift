import Foundation

/// Resolves bundled issuer PNG logo resources from `DealRadarCore`'s `Bundle.module`.
/// Maps canonical `IssuerRegistry` keys to bundled asset filenames under `IssuerLogos/`.
public enum IssuerLogoResources {
    private static let fileKeyOverrides: [String: String] = [
        "bocom": "bankcomm",
        "pab": "pingan",
        "scb": "sc",
    ]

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
        guard let fileKey = assetFileKey(for: rawIssuerOrKey) else { return nil }
        if let url = Bundle.module.url(
            forResource: fileKey,
            withExtension: "png",
            subdirectory: "IssuerLogos"
        ) {
            return url
        }
        return Bundle.module.url(forResource: fileKey, withExtension: "png")
    }
}
