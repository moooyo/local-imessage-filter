import Foundation

/// Discovery and favorites are browsing scopes. Global search and dismissal review
/// can reach records outside the feed without changing a person's preferences.
public enum OfferScope: Sendable {
    case discovery, favorites, global, dismissed
}

public enum OfferVisibility {
    public static func includes(
        _ offer: OfferRecord, scope: OfferScope, holdings: [HoldingRecord],
        catalogInitialized: Bool, includeIneligible: Bool = false
    ) -> Bool {
        guard offer.deletedAt == nil else { return false }
        guard offer.isDismissed == (scope == .dismissed) else { return false }
        switch scope {
        case .global, .dismissed: return true
        case .favorites: return offer.isFavorite
        case .discovery:
            guard isAssociated(offer, holdings: holdings) else { return false }
            return includeIneligible || FitEvaluator.evaluate(
                offer: offer, holdings: holdings, catalogInitialized: catalogInitialized
            ) != .ineligible
        }
    }

    // Recall keys deliberately preserve historical aliases for deduplication. After
    // a correction, only the current terms should drive browsing and search filters.
    static func providerKeys(for offer: OfferRecord) -> Set<String> {
        let stamps = offer.userFieldTimestamps
        let edited = ["issuer", "title", "benefit", "path"].contains { stamps[$0] != nil || stamps["unlock:" + $0] != nil }
        if edited || offer.entityKeys.isEmpty {
            return Set(IssuerRegistry.extractEntityKeys(issuer: offer.issuer, title: offer.title,
                                                        text: "\(offer.benefit) \(offer.path ?? "")"))
        }
        return Set(offer.entityKeys).union([IssuerRegistry.canonicalKey(for: offer.issuer)])
    }

    /// Association answers who can provide the offer, independently of eligibility.
    public static func isAssociated(_ offer: OfferRecord, holdings: [HoldingRecord]) -> Bool {
        let clauses = offer.fitPredicate?.clauses ?? []
        var providers = providerKeys(for: offer)
        providers.formUnion(clauses.compactMap(\.bank).map(IssuerRegistry.canonicalKey))
        providers.remove("")
        return holdings.contains { holding in
            guard holding.active, holding.kind != .region else { return false }
            if providers.contains(IssuerRegistry.canonicalKey(for: holding.institution)) { return true }
            if let network = holding.network, providers.contains(network.rawValue) { return true }
            return clauses.contains { clause in
                guard clause.bank == nil else { return false }
                if let network = clause.network, network == holding.network { return true }
                return !holding.name.isEmpty && clause.specificProduct == holding.name
            }
        }
    }
}
