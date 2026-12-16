import Foundation
import GRDB

extension FactReadItem {
    /// Supplemental observations are not edits. Never erase a known field with a partial read.
    func fillingMissing(from other: Self, singleVoucher: Bool = false) -> Self {
        .init(src: src, category: category, polarity: polarity, issuer: issuer,
              campaignName: campaignName ?? other.campaignName, summary: summary,
              quantity: singleVoucher ? 1 : quantity ?? other.quantity,
              amount: amount ?? other.amount, unit: unit ?? other.unit,
              progressKind: progressKind ?? other.progressKind, cutoffDate: cutoffDate ?? other.cutoffDate,
              credentialCode: credentialCode ?? other.credentialCode, expiresAt: expiresAt ?? other.expiresAt,
              period: period ?? other.period, cardLast4: cardLast4 ?? other.cardLast4,
              rewardKind: rewardKind ?? other.rewardKind, payoutDeadline: payoutDeadline ?? other.payoutDeadline,
              evidenceQuote: evidenceQuote ?? other.evidenceQuote)
    }

    /// Compare independent evidence, not model phrasing. An issuer's description of an
    /// activity may change between reads; a second posting still needs its own evidence.
    func matches(_ observation: EvidenceGuard.ResolvedFact, offset: Int?) -> Bool {
        let other = observation.item
        guard category == other.category, src.trimmingCharacters(in: .whitespacesAndNewlines) == observation.anchor,
              IssuerRegistry.canonicalKey(for: issuer) == IssuerRegistry.canonicalKey(for: other.issuer) else { return false }
        if let offset, let incoming = observation.offset, offset != incoming { return false }
        if let credentialCode, let code = observation.code,
           credentialCode.trimmingCharacters(in: .whitespacesAndNewlines) != code { return false }
        if let cardLast4, let card = other.cardLast4, cardLast4.filter(\.isNumber) != card.filter(\.isNumber) { return false }
        if let unit, let otherUnit = other.unit, unit != otherUnit { return false }
        // One verb can govern two independently named campaigns in a single sentence.
        if let name = campaignName, !name.isEmpty, !observation.campaign.isEmpty,
           let text = observation.block?.text, let first = text.range(of: name, options: .caseInsensitive),
           let second = text.range(of: observation.campaign, options: .caseInsensitive), !first.overlaps(second) { return false }
        if let progressKind, let kind = other.progressKind, progressKind != kind { return false }
        if let rewardKind, let kind = other.rewardKind, rewardKind != kind { return false }
        if category != .progress && category != .enrollment && category != .achievement {
            if let amount, let value = other.amount, abs(amount) != abs(value) { return false }
            if let period, let key = observation.period, period.trimmingCharacters(in: .whitespacesAndNewlines) != key { return false }
        }
        return true
    }
}

extension SourceRepository {
    struct Observation {
        var plan: FactPlan
        var evidence: EvidenceGuard.ResolvedFact
        var previous: ReceiptFact?

        mutating func combine(_ other: FactPlan) {
            let fact = plan.fact.fillingMissing(from: other.fact)
            let targets = [plan.target, other.target].compactMap { $0 }
            if plan.unresolved.isEmpty, other.unresolved.isEmpty, let owner = targets.first,
               targets.allSatisfy({ $0.id == owner.id }) {
                plan = FactPlan(fact: fact, target: owner)
            } else {
                let options = plan.unresolved + other.unresolved + targets
                plan = FactPlan(fact: fact, unresolved: options)
            }
            let identity = evidence.key
            evidence = EvidenceGuard.ResolvedFact(fact, source: evidence.source)
            evidence.key = identity
        }
    }

    /// Combine duplicate proposals before looking up prior decisions. Distinct codes occupy
    /// separate units of the same issuance, not additional units on top of its stated count.
    static func observations(_ plans: [FactPlan], source: SourceRecord, in db: Database) throws -> [Observation] {
        guard !plans.isEmpty else { return [] }
        let stored = try ReceiptFact.filter(Column("source_id") == source.id).order(Column("id")).fetchAll(db)
        var result: [Observation] = []
        let inputs = plans.map { ($0, EvidenceGuard.ResolvedFact($0.fact, source: source)) }
            .sorted { ($0.1.code == nil ? 1 : 0, $0.1.key) < ($1.1.code == nil ? 1 : 0, $1.1.key) }
        for (plan, input) in inputs {
            guard input.item.polarity != .negatedOrFailed, input.hasValidQuote else { continue }
            let batch = input.item.category == .awardDelivered && input.reward != .cashCredit && input.code == nil
            let count = batch ? max(1, input.item.quantity ?? 1) : 1
            let slots = result.indices.filter { i in
                let old = result[i]
                return old.plan.fact.polarity == plan.fact.polarity
                    && (old.evidence.campaign == input.campaign || (plan.target != nil && plan.target?.id == old.plan.target?.id))
                    && old.plan.fact.matches(input, offset: old.evidence.offset)
            }
            let unit = count > 1 ? plan.fact.fillingMissing(from: plan.fact, singleVoucher: true) : plan.fact
            let proposal = plan.target.map { FactPlan(fact: unit, target: $0) } ?? FactPlan(fact: unit, unresolved: plan.unresolved)
            for i in slots.prefix(count) { result[i].combine(proposal) }
            if slots.count >= count { continue }
            for index in slots.count..<count {
                var evidence = count > 1 ? EvidenceGuard.ResolvedFact(unit, source: source) : input
                if index > 0 { evidence.key += ":unit:\(index)" }
                result.append(Observation(plan: proposal, evidence: evidence))
            }
        }
        // Reserve exact identities for the entire batch first. A renamed sibling cannot
        // consume a dismissed row before that row's own observation is visited.
        var remaining = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
        for i in result.indices { result[i].previous = remaining.removeValue(forKey: result[i].evidence.key) }
        for i in result.indices where result[i].previous == nil && !remaining.isEmpty {
            let evidence = result[i].evidence, target = result[i].plan.target?.id
            let candidates = remaining.values.filter { $0.review.fact.matches(evidence, offset: $0.evidenceOffset) }
            let scoped = candidates.filter { row in
                guard let target else { return row.review.fact.campaignName == evidence.item.campaignName }
                return row.offerID == target || row.review.candidateOfferIds.contains(target)
            }
            let compatible = scoped.isEmpty ? candidates : scoped
            if let match = compatible.min(by: { $0.id < $1.id }) {
                result[i].previous = remaining.removeValue(forKey: match.id)
                result[i].evidence.key = match.id
            }
        }
        return result.filter { $0.plan.fact.category == .enrollment } + result.filter { $0.plan.fact.category != .enrollment }
    }
}
