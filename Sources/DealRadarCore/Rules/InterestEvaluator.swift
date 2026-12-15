import Foundation

/// Dynamic evaluation of `user_profile.interest_rules_json` combined with per-offer `follow_override`.
/// Changing an interest rule updates only the single `user_profile` row with zero fan-out writes.
public enum InterestEvaluator {
    public static func isFollowing(
        offer: OfferRecord,
        rules: [InterestRule]
    ) -> Bool {
        if let override = offer.followOverride {
            return override == .following
        }
        guard !rules.isEmpty else {
            // Default personal feed follows all offers until user adds exclusion/inclusion rules.
            return true
        }

        let excludes = rules.filter { $0.mode == .exclude }
        let includes = rules.filter { $0.mode == .include }

        if excludes.contains(where: { matches(rule: $0, offer: offer) }) {
            return false
        }
        if !includes.isEmpty {
            return includes.contains(where: { matches(rule: $0, offer: offer) })
        }
        return true
    }

    private static func matches(rule: InterestRule, offer: OfferRecord) -> Bool {
        let needle = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }

        switch rule.dimension {
        case .issuer:
            let ruleCanonical = IssuerRegistry.canonicalName(for: needle)
            let ruleKey = IssuerRegistry.canonicalKey(for: needle)
            return offer.canonicalIssuer == ruleCanonical
                || offer.entityKeys.contains(ruleKey)
                || offer.issuer.localizedCaseInsensitiveContains(needle)
        case .category:
            return offer.category.rawValue.caseInsensitiveCompare(needle) == .orderedSame
        case .network:
            let lowered = needle.lowercased()
            if offer.entityKeys.contains(lowered) { return true }
            if let fit = offer.fitPredicate {
                return fit.clauses.contains { $0.network?.rawValue == lowered }
            }
            return offer.title.localizedCaseInsensitiveContains(needle)
                || offer.benefit.localizedCaseInsensitiveContains(needle)
        case .region:
            if let fit = offer.fitPredicate,
               fit.clauses.contains(where: { ($0.region ?? "").localizedCaseInsensitiveContains(needle) }) {
                return true
            }
            return offer.title.localizedCaseInsensitiveContains(needle)
                || (offer.path ?? "").localizedCaseInsensitiveContains(needle)
        case .keyword:
            let blob = "\(offer.issuer) \(offer.canonicalIssuer) \(offer.title) \(offer.benefit) \(offer.cadence ?? "") \(offer.path ?? "")"
            return blob.localizedCaseInsensitiveContains(needle)
        }
    }
}
