import Foundation

/// OR between alternatives, AND on a single holding. An incomplete product catalog
/// cannot disprove a card requirement once the bank is represented.
public enum FitEvaluator {
    public static func evaluate(
        offer: OfferRecord, holdings: [HoldingRecord], catalogInitialized: Bool
    ) -> FitStatus {
        if let override = offer.fitOverride { return override == .eligible ? .eligible : .ineligible }
        guard let predicate = offer.fitPredicate else { return .pending }
        return evaluate(offer: offer, predicate: predicate, holdings: holdings, catalogInitialized: catalogInitialized)
    }

    public static func evaluate(
        offer: OfferRecord,
        predicate: FitPredicate?,
        holdings: [HoldingRecord],
        catalogInitialized: Bool
    ) -> FitStatus {
        if let override = offer.fitOverride { return override == .eligible ? .eligible : .ineligible }
        guard let predicate else { return .pending }
        let result = evaluate(predicate: predicate, holdings: holdings, catalogInitialized: catalogInitialized)
        if result == .eligible && (offer.audience == .invited || offer.audience == .newCustomer) { return .pending }
        return result
    }

    public static func evaluate(
        predicate: FitPredicate, holdings: [HoldingRecord], catalogInitialized: Bool
    ) -> FitStatus {
        let cards = holdings.filter { $0.active && $0.kind != .region }
        let unknown = predicate.hasUnmodeledCondition || !predicate.unknownNotes.isEmpty
        if predicate.clauses.isEmpty && predicate.exclusions.isEmpty { return unknown ? .pending : .eligible }
        let clauses = predicate.clauses.isEmpty ? [SingleCardClause()] : predicate.clauses
        let cleanedExclusions = cleanExclusions(predicate.exclusions)
        var result: FitStatus = .ineligible
        for clause in clauses {
            let bank = clause.bank.map(IssuerRegistry.canonicalName) ?? ""
            var matchedAnyCandidate = false
            for card in cards where bank.isEmpty || card.canonicalInstitution == bank {
                matchedAnyCandidate = true
                let exclusion = cleanedExclusions.isEmpty ? .eligible : exclusionStatus(card, cleanedRules: cleanedExclusions)
                if exclusion == .ineligible { continue }
                if unknown || exclusion == .pending || !meetsRequirements(card, clause) {
                    result = .pending
                } else {
                    return .eligible
                }
            }
            if !matchedAnyCandidate {
                if !catalogInitialized || clause.audience == .newCustomer || predicate.clauses.isEmpty { result = .pending }
            }
        }
        return result
    }

    private static func meetsRequirements(_ card: HoldingRecord, _ clause: SingleCardClause) -> Bool {
        if clause.audience == .newCustomer || clause.audience == .invited { return false }
        if let type = clause.cardType, card.cardType != type { return false }
        if let network = clause.network, card.network != network { return false }
        if let minimum = clause.minTier, card.tier.map({ $0 >= minimum }) != true { return false }
        if let product = clause.specificProduct?.trimmingCharacters(in: .whitespacesAndNewlines),
           !product.isEmpty, !card.name.localizedCaseInsensitiveContains(product) { return false }
        // A personal region is not evidence of where a card was issued.
        if let region = clause.region?.trimmingCharacters(in: .whitespacesAndNewlines), !region.isEmpty,
           card.region?.contains(region) != true { return false }
        return true
    }

    private static let exclusionAffixRegex = try! NSRegularExpression(
        pattern: #"^(?:不含|不包括|不适用|排除)|(?:除外|不参与|不适用)$"#
    )

    private static func cleanExclusions(_ rules: [String]) -> [String] {
        guard !rules.isEmpty else { return [] }
        return rules.map { rule in
            exclusionAffixRegex.stringByReplacingMatches(
                in: rule,
                range: NSRange(rule.startIndex..<rule.endIndex, in: rule),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func exclusionStatus(_ card: HoldingRecord, cleanedRules: [String]) -> FitStatus {
        var result = FitStatus.eligible
        for excluded in cleanedRules {
            guard !excluded.isEmpty else { result = .pending; continue }
            if card.name.localizedCaseInsensitiveContains(excluded) { return .ineligible }
            if excluded == "信用卡" || excluded == "借记卡" {
                guard let type = card.cardType else { result = .pending; continue }
                if type == (excluded == "信用卡" ? .credit : .debit) { return .ineligible }
            } else if let network = CardNetwork(rawValue: IssuerRegistry.canonicalKey(for: excluded)) {
                guard let actual = card.network else { result = .pending; continue }
                if actual == network { return .ineligible }
            } else if excluded == "附属卡" {
                switch card.holdingMetadata.isPrimaryCard {
                case false: return .ineligible
                case true: break
                case nil: if !card.name.contains("主卡") { result = .pending }
                }
            } else if !excluded.hasSuffix("卡") || card.name.isEmpty {
                // Never bless an unmodeled exclusion as a known match.
                result = .pending
            }
        }
        return result
    }
}
