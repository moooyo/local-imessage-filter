import Foundation

/// Discovery and favorites are browsing scopes. Global search and dismissal review
/// can reach records outside the feed without changing a person's preferences.
public enum OfferScope: Sendable {
    case discovery, favorites, global, dismissed
}

public enum OfferVisibility {
    public static func includes(
        _ offer: OfferRecord, scope: OfferScope, holdings: [HoldingRecord],
        catalogInitialized: Bool, includeIneligible: Bool = false, now: Date = Date()
    ) -> Bool {
        includes(
            offer, scope: scope, holdings: holdings,
            catalogInitialized: catalogInitialized,
            includeIneligible: includeIneligible,
            providerKeys: nil, now: now
        )
    }

    static func includes(
        _ offer: OfferRecord, scope: OfferScope, holdings: [HoldingRecord],
        catalogInitialized: Bool, includeIneligible: Bool = false,
        providerKeys: Set<String>?, now: Date
    ) -> Bool {
        guard offer.deletedAt == nil else { return false }
        guard offer.isDismissed == (scope == .dismissed) else { return false }
        switch scope {
        case .global, .dismissed: return true
        case .favorites: return offer.isFavorite && !hasEnded(offer, now: now)
        case .discovery:
            guard !hasEnded(offer, now: now), isAssociated(offer, holdings: holdings, providerKeys: providerKeys) else { return false }
            return includeIneligible || FitEvaluator.evaluate(
                offer: offer, holdings: holdings, catalogInitialized: catalogInitialized
            ) != .ineligible
        }
    }

    private static func hasEnded(_ offer: OfferRecord, now: Date) -> Bool {
        guard let raw = offer.deadline, let deadline = CalendarPlanner.parseDeadline(raw) else { return false }
        switch deadline {
        case .timed(let date): return date <= now
        case .dateOnly(let day):
            return day < CalendarPlanner.civilDate(of: now, in: CalendarPlanner.governingTimeZone(for: offer))
        }
    }

    static func normalizeProviderKeys(_ rawKeys: [String]) -> [String] {
        Set(rawKeys.map(IssuerRegistry.canonicalKey).filter { !$0.isEmpty }).sorted()
    }

    /// Unified current provider keys from visible fields, payment channel,
    /// eligibility clauses, and explicit persisted associations.
    /// Historical `entityKeys` remain dedicated to deduplication recall.
    public static func providerKeys(for offer: OfferRecord) -> Set<String> {
        let channel = offer.planningRules?.paymentChannel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var keys = Set(IssuerRegistry.extractEntityKeys(
            issuer: offer.issuer,
            title: offer.title,
            text: "\(offer.benefit) \(offer.path ?? "") \(channel)"
        ))
        if !channel.isEmpty {
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: channel) {
                keys.insert(known.key)
            } else if !channel.contains(where: { $0.isPunctuation || $0.isWhitespace }) {
                keys.insert(IssuerRegistry.canonicalKey(for: channel))
            }
        }
        for clause in offer.fitPredicate?.clauses ?? [] {
            let bankKey = clause.bank.map(IssuerRegistry.canonicalKey) ?? ""
            if !bankKey.isEmpty {
                keys.insert(bankKey)
            } else if let network = clause.network {
                keys.insert(network.rawValue)
            }
        }
        if offer.providerKeysJSON != "[]" {
            keys.formUnion(offer.providerKeys)
        }
        keys.remove("")
        return keys
    }

    /// Association answers who can provide the offer, independently of eligibility.
    public static func isAssociated(_ offer: OfferRecord, holdings: [HoldingRecord]) -> Bool {
        isAssociated(offer, holdings: holdings, providerKeys: nil)
    }

    static func isAssociated(
        _ offer: OfferRecord, holdings: [HoldingRecord], providerKeys precomputed: Set<String>?
    ) -> Bool {
        let clauses = offer.fitPredicate?.clauses ?? []
        let providers = precomputed ?? providerKeys(for: offer)
        return holdings.contains { holding in
            guard holding.active, holding.kind != .region else { return false }
            if providers.contains(IssuerRegistry.canonicalKey(for: holding.institution)) { return true }
            if let network = holding.network, providers.contains(network.rawValue) { return true }
            return clauses.contains { clause in
                let bankKey = clause.bank.map(IssuerRegistry.canonicalKey) ?? ""
                guard bankKey.isEmpty else { return false }
                guard let product = clause.specificProduct?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !product.isEmpty else { return false }
                let holdingName = holding.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !holdingName.isEmpty && product == holdingName
            }
        }
    }
}
