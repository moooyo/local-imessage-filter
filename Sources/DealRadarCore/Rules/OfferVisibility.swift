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

    /// Single campaign-cutoff predicate shared by discovery/favorites visibility and backfill fit-extraction gating.
    public static func hasEnded(_ offer: OfferRecord, now: Date = Date()) -> Bool {
        guard let cutoff = CalendarPlanner.offerValidityCutoff(for: offer) else { return false }
        return now >= cutoff
    }

    static func normalizeProviderKeys(_ rawKeys: [String]) -> [String] {
        Set(rawKeys.map(IssuerRegistry.canonicalKey).filter { !$0.isEmpty }).sorted()
    }

    static func isBankIssuer(_ rawIssuer: String) -> Bool {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: trimmed) {
            return known.domain == .bank
        }
        let lowered = trimmed.lowercased()
        return trimmed.contains("银行") || trimmed.contains("銀行") || lowered.contains("bank")
    }

    /// Returns the effective `FitPredicate` for `offer`, neutralizing single-bank predicates that
    /// conflict with a user-protected bank issuer unless independent co-brand or partner-bank
    /// evidence supports that clause bank.
    public static func effectiveFitPredicate(for offer: OfferRecord) -> FitPredicate? {
        guard let predicate = offer.fitPredicate else { return nil }
        return reconciledFitPredicate(predicate, for: offer, previousIssuerKey: nil).predicate
    }

    static func reconciledFitPredicate(
        _ predicate: FitPredicate,
        for offer: OfferRecord,
        previousIssuerKey: String?
    ) -> (predicate: FitPredicate, wasReconciled: Bool) {
        guard offer.isFieldProtected("issuer"),
              isBankIssuer(offer.issuer),
              !predicate.clauses.isEmpty else {
            return (predicate, false)
        }
        let issuerKey = IssuerRegistry.canonicalKey(for: offer.issuer)
        guard !issuerKey.isEmpty else { return (predicate, false) }

        let clauseBankKeys = Set(
            predicate.clauses
                .compactMap { $0.bank.map(IssuerRegistry.canonicalKey) }
                .filter { !$0.isEmpty }
        )
        // Multi-bank predicates or predicates that already include the corrected bank represent
        // joint / co-brand campaigns rather than a single misattributed issuer.
        guard clauseBankKeys.count == 1, let clauseBankKey = clauseBankKeys.first, clauseBankKey != issuerKey else {
            return (predicate, false)
        }

        // At edit time, only a predicate derived from the replaced issuer conflicts.
        if let previousIssuerKey, !previousIssuerKey.isEmpty, clauseBankKey != previousIssuerKey {
            return (predicate, false)
        }

        // At read/sync time, if historical entityKeys are populated and do not contain clauseBankKey,
        // the clause bank was not derived from a replaced issuer.
        if previousIssuerKey == nil, !offer.entityKeys.isEmpty, !offer.entityKeys.contains(clauseBankKey) {
            return (predicate, false)
        }

        // Preserve explicit or evidenced co-brand / partner-bank associations.
        if offer.providerKeysJSON != "[]", offer.providerKeys.contains(clauseBankKey) {
            return (predicate, false)
        }
        let channel = offer.planningRules?.paymentChannel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let visibleTermKeys = Set(IssuerRegistry.extractEntityKeys(
            issuer: "",
            title: offer.title,
            text: "\(offer.benefit) \(offer.path ?? "") \(channel)"
        ))
        if visibleTermKeys.contains(clauseBankKey) {
            return (predicate, false)
        }
        let evidenceText = offer.evidence.map(\.note).joined(separator: " ")
        if !evidenceText.isEmpty {
            let evidenceKeys = Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: evidenceText))
            if evidenceKeys.contains(clauseBankKey) && evidenceKeys.contains(issuerKey) {
                return (predicate, false)
            }
        }

        let banklessClauses = predicate.clauses.filter { ($0.bank.map(IssuerRegistry.canonicalKey) ?? "").isEmpty }
        let correctedClause = SingleCardClause(
            bank: offer.canonicalIssuer,
            audience: offer.audience == .newCustomer ? .newCustomer : nil
        )
        var notes = predicate.unknownNotes
        let marker = "issuer_corrected_fit_pending"
        if !notes.contains(marker) { notes.append(marker) }
        let sanitized = FitPredicate(
            clauses: [correctedClause] + banklessClauses,
            exclusions: [],
            hasUnmodeledCondition: true,
            unknownNotes: notes
        )
        return (sanitized, true)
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
        for clause in effectiveFitPredicate(for: offer)?.clauses ?? [] {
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
        let clauses = effectiveFitPredicate(for: offer)?.clauses ?? []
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
