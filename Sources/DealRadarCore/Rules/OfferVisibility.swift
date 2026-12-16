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

    private static let issuerCorrectedFitMarker = "issuer_corrected_fit_pending"

    private static func cardNetwork(for rawIssuer: String) -> CardNetwork? {
        guard let known = IssuerRegistry.matchKnownIssuer(rawIssuer: rawIssuer), known.domain == .cardNetwork else { return nil }
        return CardNetwork(rawValue: known.key)
    }

    static func reconciledFitPredicate(
        _ predicate: FitPredicate,
        for offer: OfferRecord,
        previousIssuer: String? = nil,
        requireIssuerLock: Bool = true
    ) -> (predicate: FitPredicate, wasReconciled: Bool) {
        guard (!requireIssuerLock || offer.isFieldProtected("issuer")), !predicate.clauses.isEmpty else {
            return (predicate, false)
        }
        let targetIsBank = isBankIssuer(offer.issuer), targetNetwork = cardNetwork(for: offer.issuer)
        let issuerKey = IssuerRegistry.canonicalKey(for: offer.issuer)
        guard (targetIsBank || targetNetwork != nil), !issuerKey.isEmpty else { return (predicate, false) }

        let audience: AudienceScope? = offer.audience == .newCustomer ? .newCustomer : nil
        let targetClause = targetIsBank
            ? SingleCardClause(bank: offer.canonicalIssuer, audience: audience)
            : SingleCardClause(network: targetNetwork, audience: audience)

        func buildReconciled(keeping other: [SingleCardClause]) -> FitPredicate {
            var clauses = [targetClause]
            for c in other where !clauses.contains(c) { clauses.append(c) }
            var notes = predicate.unknownNotes
            if !notes.contains(issuerCorrectedFitMarker) { notes.append(issuerCorrectedFitMarker) }
            return FitPredicate(clauses: clauses, exclusions: [], hasUnmodeledCondition: true, unknownNotes: notes)
        }

        let clauseBankKeys = Set(predicate.clauses.compactMap { $0.bank.map(IssuerRegistry.canonicalKey) }.filter { !$0.isEmpty })

        // Re-reconcile a clause synthesized by an earlier issuer edit (e.g. bank -> network -> bank).
        if clauseBankKeys.isEmpty, predicate.unknownNotes.contains(issuerCorrectedFitMarker) {
            let prevNet = previousIssuer.flatMap(cardNetwork(for:))
            guard let idx = predicate.clauses.firstIndex(where: { c in
                c.bank == nil && c.cardType == nil && c.minTier == nil && c.specificProduct == nil && c.region == nil
                    && c.network.map { net in prevNet.map { net == $0 } ?? (net != targetNetwork) } == true
            }), predicate.clauses[idx] != targetClause else { return (predicate, false) }
            var remaining = predicate.clauses
            remaining.remove(at: idx)
            return (buildReconciled(keeping: remaining), true)
        }

        guard clauseBankKeys.count == 1, let clauseBankKey = clauseBankKeys.first, clauseBankKey != issuerKey else {
            return (predicate, false)
        }

        // Preserve designated partner banks that were never the replaced issuer.
        let prevBankKey = previousIssuer.flatMap { isBankIssuer($0) ? IssuerRegistry.canonicalKey(for: $0) : nil }
        if let prevBankKey, !prevBankKey.isEmpty, clauseBankKey != prevBankKey { return (predicate, false) }
        if prevBankKey == nil, !offer.entityKeys.isEmpty, !offer.entityKeys.contains(clauseBankKey) { return (predicate, false) }

        // Preserve explicit or evidenced co-brand / partner-bank associations.
        if (offer.providerKeysJSON != "[]" && offer.providerKeys.contains(clauseBankKey))
            || visibleTermKeys(for: offer).contains(clauseBankKey) {
            return (predicate, false)
        }
        let evidenceKeys = evidenceEntityKeys(for: offer.evidence)
        if evidenceKeys.contains(clauseBankKey) && evidenceKeys.contains(issuerKey) { return (predicate, false) }

        let bankless = predicate.clauses.filter { ($0.bank.map(IssuerRegistry.canonicalKey) ?? "").isEmpty }
        return (buildReconciled(keeping: bankless), true)
    }

    private static func visibleTermKeys(for offer: OfferRecord) -> Set<String> {
        let channel = offer.planningRules?.paymentChannel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var keys = Set(IssuerRegistry.extractEntityKeys(issuer: "", title: offer.title, text: "\(offer.benefit) \(offer.path ?? "") \(channel)"))
        if !channel.isEmpty {
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: channel) {
                keys.insert(known.key)
            } else if !channel.contains(where: { $0.isPunctuation || $0.isWhitespace }) {
                keys.insert(IssuerRegistry.canonicalKey(for: channel))
            }
        }
        keys.remove("")
        return keys
    }

    private static func evidenceEntityKeys(for evidence: [OfferEvidence]) -> Set<String> {
        var keys = Set(evidence.compactMap { $0.speaker.flatMap(IssuerRegistry.matchSenderShortcode)?.key })
        let notes = evidence.map(\.note).joined(separator: " ")
        if !notes.isEmpty { keys.formUnion(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: notes)) }
        keys.remove("")
        return keys
    }

    /// Unified current provider keys from visible fields, payment channel,
    /// eligibility clauses, and explicit persisted associations.
    /// Historical `entityKeys` remain dedicated to deduplication recall.
    public static func providerKeys(for offer: OfferRecord) -> Set<String> {
        var keys = visibleTermKeys(for: offer)
        keys.formUnion(IssuerRegistry.extractEntityKeys(issuer: offer.issuer, title: "", text: ""))
        for clause in offer.fitPredicate?.clauses ?? [] {
            let bankKey = clause.bank.map(IssuerRegistry.canonicalKey) ?? ""
            if !bankKey.isEmpty { keys.insert(bankKey) }
            else if let network = clause.network { keys.insert(network.rawValue) }
        }
        if offer.providerKeysJSON != "[]" { keys.formUnion(offer.providerKeys) }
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
