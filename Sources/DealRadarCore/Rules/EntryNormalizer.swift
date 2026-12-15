import Foundation

/// Normalizes entry URLs and passphrases, deduplicates identical text + poster QR URLs,
/// and sorts actionable primary entries (enrollment / claim / redemption) first.
public enum EntryNormalizer {
    /// Trims whitespace and trailing slashes, lowercases scheme and host,
    /// while strictly preserving case-sensitive paths and query parameters.
    public static func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed) else {
            return trimmed
        }
        if let scheme = comps.scheme {
            comps.scheme = scheme.lowercased()
        }
        if let host = comps.host {
            comps.host = host.lowercased()
        }
        while comps.path.count > 1 && comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        if comps.path == "/" {
            comps.path = ""
        }
        return comps.string ?? trimmed
    }

    public static func normalizedKey(for entry: OfferEntry) -> String {
        switch entry.kind {
        case .url:
            return "url::\(normalizeURL(entry.value))"
        case .passphrase:
            return "pass::\(entry.value.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// Merges and deduplicates entries across text links and Vision-decoded poster QR codes.
    /// Identical URLs merge into a single row with `fromPoster = true` when corroborated by a poster QR,
    /// retaining the highest-priority purpose and any OpenGraph preview metadata.
    public static func mergeAndSort(_ entries: [OfferEntry]) -> [OfferEntry] {
        var mergedByKey: [String: OfferEntry] = [:]
        var order: [String] = []

        for rawEntry in entries {
            let normalizedValue: String
            switch rawEntry.kind {
            case .url:
                normalizedValue = normalizeURL(rawEntry.value)
            case .passphrase:
                normalizedValue = rawEntry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !normalizedValue.isEmpty else { continue }
            let clean = OfferEntry(
                label: rawEntry.label,
                kind: rawEntry.kind,
                value: normalizedValue,
                purpose: rawEntry.purpose,
                fromPoster: rawEntry.fromPoster,
                sourceId: rawEntry.sourceId,
                previewTitle: rawEntry.previewTitle,
                previewDescription: rawEntry.previewDescription,
                previewImageHash: rawEntry.previewImageHash
            )
            let key = normalizedKey(for: clean)
            if let existing = mergedByKey[key] {
                let bestPurpose = purposePriority(clean.purpose) < purposePriority(existing.purpose)
                    ? clean.purpose
                    : existing.purpose
                let bestLabel = (bestPurpose == clean.purpose && !clean.label.isEmpty)
                    ? clean.label
                    : existing.label
                mergedByKey[key] = OfferEntry(
                    label: bestLabel,
                    kind: existing.kind,
                    value: existing.value,
                    purpose: bestPurpose,
                    fromPoster: existing.fromPoster || clean.fromPoster,
                    sourceId: existing.sourceId ?? clean.sourceId,
                    previewTitle: existing.previewTitle ?? clean.previewTitle,
                    previewDescription: existing.previewDescription ?? clean.previewDescription,
                    previewImageHash: existing.previewImageHash ?? clean.previewImageHash
                )
            } else {
                mergedByKey[key] = clean
                order.append(key)
            }
        }

        let unique = order.compactMap { mergedByKey[$0] }
        return unique.sorted { lhs, rhs in
            let lp = purposePriority(lhs.purpose)
            let rp = purposePriority(rhs.purpose)
            if lp != rp { return lp < rp }
            if lhs.fromPoster != rhs.fromPoster { return lhs.fromPoster && !rhs.fromPoster }
            return lhs.value < rhs.value
        }
    }

    private static func purposePriority(_ purpose: QRPurpose) -> Int {
        switch purpose {
        case .enrollment: return 0
        case .claim: return 1
        case .redemption: return 2
        case .lookup: return 3
        case .reference: return 4
        case .follow, .support, .referral, .unknown: return 5
        }
    }
}
