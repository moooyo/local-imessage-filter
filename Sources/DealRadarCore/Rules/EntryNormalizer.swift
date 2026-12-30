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
        while comps.percentEncodedPath.count > 1 && comps.percentEncodedPath.hasSuffix("/") {
            comps.percentEncodedPath.removeLast()
        }
        if comps.percentEncodedPath == "/" {
            comps.percentEncodedPath = ""
        }
        return comps.string ?? trimmed
    }

    /// Group only by the normalized destination. Rank distinct original contributions
    /// without flattening their metadata into a synthetic source on every merge.
    public static func mergeAndSort(_ entries: [OfferEntry]) -> [OfferEntry] {
        struct Destination: Hashable {
            let kind: EntryKind
            let value: String
        }
        var groups: [Destination: Set<OfferEntry.SourceAttribution>] = [:]
        for entry in entries {
            let value = entry.kind == .url ? normalizeURL(entry.value) : entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            groups[Destination(kind: entry.kind, value: value), default: []].formUnion(entry.attributions)
        }
        return groups.compactMap { destination, contributions in
            OfferEntry(kind: destination.kind, value: destination.value, ranked: contributions.sorted(by: preferred))
        }.sorted { lhs, rhs in
            let lp = purposePriority(lhs.purpose), rp = purposePriority(rhs.purpose)
            if lp != rp { return lp < rp }
            if lhs.fromPoster != rhs.fromPoster { return lhs.fromPoster }
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.kind.rawValue < rhs.kind.rawValue
        }
    }

    private static func preferred(_ lhs: OfferEntry.SourceAttribution, _ rhs: OfferEntry.SourceAttribution) -> Bool {
        let lp = purposePriority(lhs.purpose), rp = purposePriority(rhs.purpose)
        if lp != rp { return lp < rp }
        if lhs.purpose != rhs.purpose { return lhs.purpose.rawValue < rhs.purpose.rawValue }
        if lhs.fromPoster != rhs.fromPoster { return lhs.fromPoster }
        if lhs.label.isEmpty != rhs.label.isEmpty { return !lhs.label.isEmpty }
        if lhs.label != rhs.label { return lhs.label.utf8.lexicographicallyPrecedes(rhs.label.utf8) }
        if lhs.sourceId != rhs.sourceId {
            switch (lhs.sourceId, rhs.sourceId) {
            case (let a?, let b?): return a < b
            case (_?, nil): return true
            case (nil, _): return false
            }
        }
        return CoreJSON.encode(lhs).utf8.lexicographicallyPrecedes(CoreJSON.encode(rhs).utf8)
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
