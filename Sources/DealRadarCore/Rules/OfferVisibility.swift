import Foundation

/// Discovery and favorites are browsing scopes. Global search and dismissal review
/// can reach records outside the feed without changing a person's preferences.
public enum OfferScope: Sendable {
    case discovery, favorites, global, dismissed
}

public enum OfferVisibility {
    public static func includes(
        _ offer: OfferRecord, scope: OfferScope, holdings: [HoldingRecord],
        catalogInitialized: Bool, includeIneligible: Bool = false,
        ignoredSeriesKeys: Set<String> = [], now: Date = Date()
    ) -> Bool {
        includes(
            offer, scope: scope, holdings: holdings,
            catalogInitialized: catalogInitialized,
            includeIneligible: includeIneligible,
            ignoredSeriesKeys: ignoredSeriesKeys,
            providerKeys: nil, now: now
        )
    }

    static func includes(
        _ offer: OfferRecord, scope: OfferScope, holdings: [HoldingRecord],
        catalogInitialized: Bool, includeIneligible: Bool = false,
        ignoredSeriesKeys: Set<String> = [],
        providerKeys: Set<String>?, now: Date,
        evaluatedFit: FitStatus? = nil,
        predecodedPredicate: FitPredicate?? = nil
    ) -> Bool {
        guard offer.deletedAt == nil else { return false }
        guard offer.isDismissed == (scope == .dismissed) else { return false }
        switch scope {
        case .global, .dismissed: return true
        case .favorites: return offer.isFavorite && !hasEnded(offer, now: now)
        case .discovery:
            if !ignoredSeriesKeys.isEmpty && ignoredSeriesKeys.contains(offer.effectiveSeriesKey) {
                return false
            }
            let hasActiveHoldings = holdings.contains { $0.active && $0.kind != .region }
            var decodedPredicateCache = predecodedPredicate
            func resolvePredicate() -> FitPredicate? {
                if let cached = decodedPredicateCache { return cached }
                let decoded = offer.fitPredicate
                decodedPredicateCache = .some(decoded)
                return decoded
            }
            guard !hasEnded(offer, now: now),
                  offer.isManual
                    || (!catalogInitialized && !hasActiveHoldings)
                    || isAssociated(offer, holdings: holdings, providerKeys: providerKeys, resolvePredicate: resolvePredicate) else {
                return false
            }
            if includeIneligible { return true }
            let fit = evaluatedFit ?? FitEvaluator.evaluate(
                offer: offer,
                predicate: resolvePredicate(),
                holdings: holdings,
                catalogInitialized: catalogInitialized
            )
            return fit != .ineligible
        }
    }

    public static let staleUndatedOfferMaxAgeDays: Double = 90

    private static let recurringCadenceKeywords = [
        "每周", "每月", "每日", "每天", "每逢", "逢周", "每季", "每年", "每期", "长期",
    ]

    /// Single campaign-cutoff predicate shared by discovery/favorites visibility and backfill fit-extraction gating.
    /// Non-manual offers with neither an explicit deadline nor a recurring cadence auto-archive after 90 days.
    public static func hasEnded(_ offer: OfferRecord, now: Date = Date()) -> Bool {
        if let cutoff = CalendarPlanner.offerValidityCutoff(for: offer) {
            return now >= cutoff
        }
        guard !offer.isManual else { return false }
        let rawDeadline = offer.deadline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard rawDeadline.isEmpty else { return false }
        if let cadence = offer.cadence?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cadence.isEmpty,
           recurringCadenceKeywords.contains(where: { cadence.contains($0) }) {
            return false
        }
        guard let published = ISO8601Timestamp.date(from: offer.publishedAt) else { return false }
        return now.timeIntervalSince(published) >= staleUndatedOfferMaxAgeDays * 86_400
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

        if let previousIssuer {
            let prevKey = IssuerRegistry.canonicalKey(for: previousIssuer)
            if !prevKey.isEmpty && prevKey == issuerKey { return (predicate, false) }
        }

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

        func isPreservedCoBrand(_ key: String) -> Bool {
            if (offer.providerKeysJSON != "[]" && offer.providerKeys.contains(key))
                || visibleTermKeys(for: offer).contains(key) {
                return true
            }
            let evidenceKeys = evidenceEntityKeys(for: offer.evidence)
            return evidenceKeys.contains(key) && evidenceKeys.contains(issuerKey)
        }

        // Replace only clauses explicitly traceable to a replaced card-network issuer
        // (e.g. UnionPay -> CMB, or ICBC -> UnionPay -> CMB); never guess when `previousIssuer` is nil.
        if let prevNet = previousIssuer.flatMap(cardNetwork(for:)) {
            let prevNetKey = prevNet.rawValue
            guard prevNetKey != issuerKey, !isPreservedCoBrand(prevNetKey) else { return (predicate, false) }
            guard predicate.clauses.contains(where: { $0.bank == nil && $0.network == prevNet }) else {
                return (predicate, false)
            }
            let remaining = predicate.clauses.filter { !($0.bank == nil && $0.network == prevNet) }
            let rebuilt = buildReconciled(keeping: remaining)
            return rebuilt == predicate ? (predicate, false) : (rebuilt, true)
        }

        let clauseBankKeys = Set(predicate.clauses.compactMap { $0.bank.map(IssuerRegistry.canonicalKey) }.filter { !$0.isEmpty })
        guard clauseBankKeys.count == 1, let clauseBankKey = clauseBankKeys.first, clauseBankKey != issuerKey else {
            return (predicate, false)
        }

        // Preserve designated partner banks that were never the replaced issuer.
        if let previousIssuer {
            guard isBankIssuer(previousIssuer), IssuerRegistry.canonicalKey(for: previousIssuer) == clauseBankKey else {
                return (predicate, false)
            }
        } else if !offer.entityKeys.isEmpty, !offer.entityKeys.contains(clauseBankKey) {
            return (predicate, false)
        }

        // Preserve explicit or evidenced co-brand / partner-bank associations.
        if isPreservedCoBrand(clauseBankKey) { return (predicate, false) }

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
        providerKeys(for: offer, fitPredicate: offer.fitPredicate)
    }

    static func providerKeys(for offer: OfferRecord, fitPredicate: FitPredicate?) -> Set<String> {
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
        for clause in fitPredicate?.clauses ?? [] {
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
        isAssociated(offer, holdings: holdings, providerKeys: nil, resolvePredicate: { offer.fitPredicate })
    }

    static func isAssociated(
        _ offer: OfferRecord,
        holdings: [HoldingRecord],
        providerKeys precomputed: Set<String>?,
        resolvePredicate: () -> FitPredicate?
    ) -> Bool {
        let providers = precomputed ?? providerKeys(for: offer, fitPredicate: resolvePredicate())
        // Fast path: match holding institution or card network against providerKeys before decoding fitPredicate.
        var hasEligibleHolding = false
        for holding in holdings where holding.active && holding.kind != .region {
            hasEligibleHolding = true
            if providers.contains(IssuerRegistry.canonicalKey(for: holding.institution)) { return true }
            if let network = holding.network, providers.contains(network.rawValue) { return true }
        }
        guard hasEligibleHolding, offer.fitJSON != nil else { return false }
        let clauses = resolvePredicate()?.clauses ?? []
        guard !clauses.isEmpty else { return false }
        return holdings.contains { holding in
            guard holding.active, holding.kind != .region else { return false }
            let holdingName = holding.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !holdingName.isEmpty else { return false }
            return clauses.contains { clause in
                let bankKey = clause.bank.map(IssuerRegistry.canonicalKey) ?? ""
                guard bankKey.isEmpty else { return false }
                guard let product = clause.specificProduct?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !product.isEmpty else { return false }
                return product == holdingName
            }
        }
    }
}
