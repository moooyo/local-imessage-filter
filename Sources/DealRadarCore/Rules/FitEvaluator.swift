import Foundation

/// Kleene 3-valued flat-DNF single-card eligibility evaluator (`适用` / `待定` / `不适用`).
public enum FitEvaluator {
    private enum TriBool {
        case `true`
        case `false`
        case unknown

        static func and(_ values: [TriBool]) -> TriBool {
            if values.contains(.false) { return .false }
            if values.contains(.unknown) { return .unknown }
            return .true
        }

        static func or(_ values: [TriBool]) -> TriBool {
            if values.contains(.true) { return .true }
            if values.contains(.unknown) { return .unknown }
            return .false
        }
    }

    /// Evaluates effective fit for an offer, honoring explicit user `fitOverride` first,
    /// then evaluating `offers.fit_json` dynamically against active `holdings`.
    public static func evaluate(
        offer: OfferRecord,
        holdings: [HoldingRecord],
        catalogInitialized: Bool
    ) -> FitStatus {
        if let override = offer.fitOverride {
            return override == .eligible ? .eligible : .ineligible
        }
        guard let predicate = offer.fitPredicate else {
            return .pending
        }
        return evaluate(predicate: predicate, holdings: holdings, catalogInitialized: catalogInitialized)
    }

    public static func evaluate(
        predicate: FitPredicate,
        holdings: [HoldingRecord],
        catalogInitialized: Bool
    ) -> FitStatus {
        let activeCards = holdings.filter { $0.active && ($0.kind == .card || $0.kind == .account) }
        let activeRegions = holdings.filter { $0.active && $0.kind == .region }.map(\.name)

        if predicate.clauses.isEmpty {
            return (predicate.hasUnmodeledCondition || !predicate.unknownNotes.isEmpty) ? .pending : .eligible
        }

        var clauseResults: [TriBool] = []
        for clause in predicate.clauses {
            let clauseCanonicalBank = clause.bank.map { IssuerRegistry.canonicalName(for: $0) }

            if let reqBank = clauseCanonicalBank, !reqBank.isEmpty {
                let bankCards = activeCards.filter {
                    IssuerRegistry.canonicalName(for: $0.canonicalInstitution) == reqBank
                }
                if bankCards.isEmpty {
                    // Before catalog initialization, missing holdings mean unknown (待定);
                    // after initialization, holding no card at the required bank means ineligible (不适用),
                    // EXCEPT new_customer requirements which missing catalog history can never prove.
                    if !catalogInitialized || clause.audience == .newCustomer {
                        clauseResults.append(.unknown)
                    } else {
                        clauseResults.append(.false)
                    }
                    continue
                }
                clauseResults.append(
                    evaluateSingleCardClause(clause, against: bankCards, activeRegions: activeRegions)
                )
            } else {
                if activeCards.isEmpty && !catalogInitialized {
                    clauseResults.append(.unknown)
                    continue
                }
                clauseResults.append(
                    evaluateSingleCardClause(clause, against: activeCards, activeRegions: activeRegions)
                )
            }
        }

        let overall = TriBool.or(clauseResults)
        switch overall {
        case .false:
            return .ineligible
        case .unknown:
            return .pending
        case .true:
            if predicate.hasUnmodeledCondition || !predicate.unknownNotes.isEmpty {
                return .pending
            }
            return .eligible
        }
    }

    private static func evaluateSingleCardClause(
        _ clause: SingleCardClause,
        against cards: [HoldingRecord],
        activeRegions: [String]
    ) -> TriBool {
        guard !cards.isEmpty else { return .false }
        var perCard: [TriBool] = []

        for card in cards {
            var checks: [TriBool] = []

            if let reqType = clause.cardType {
                if let actualType = card.cardType {
                    checks.append(actualType == reqType ? .true : .false)
                } else {
                    checks.append(.unknown)
                }
            }

            if let reqNet = clause.network {
                if let actualNet = card.network {
                    checks.append(actualNet == reqNet ? .true : .false)
                } else {
                    checks.append(.unknown)
                }
            }

            if let reqTier = clause.minTier {
                if let actualTier = card.tier {
                    checks.append(actualTier >= reqTier ? .true : .false)
                } else {
                    checks.append(.unknown)
                }
            }

            if let reqProd = clause.specificProduct?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reqProd.isEmpty {
                let cardName = card.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if cardName.localizedCaseInsensitiveContains(reqProd)
                    || reqProd.localizedCaseInsensitiveContains(cardName) {
                    checks.append(.true)
                } else {
                    // Holding another card at the bank leaves specific-product check unknown (待定) rather than false kill.
                    checks.append(.unknown)
                }
            }

            if let reqRegion = clause.region?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reqRegion.isEmpty {
                let candidateRegions = ([card.region].compactMap { $0 } + activeRegions)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if candidateRegions.isEmpty {
                    checks.append(.unknown)
                } else if candidateRegions.contains(where: { $0.contains(reqRegion) || reqRegion.contains($0) }) {
                    checks.append(.true)
                } else {
                    checks.append(.false)
                }
            }

            if clause.audience == .newCustomer || clause.audience == .invited {
                checks.append(.unknown)
            }

            perCard.append(checks.isEmpty ? .true : TriBool.and(checks))
        }

        return TriBool.or(perCard)
    }
}
