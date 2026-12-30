import Foundation
import GRDB

extension FactReadItem {
    /// Supplemental observations are not edits. Never erase a known field with a partial read.
    func fillingMissing(from other: Self, singleVoucher: Bool = false, excludingCredential: Bool = false) -> Self {
        .init(src: src, category: category, polarity: polarity, issuer: issuer,
              campaignName: campaignName ?? other.campaignName, summary: summary,
              quantity: singleVoucher ? 1 : quantity ?? other.quantity,
              amount: amount ?? other.amount, unit: unit ?? other.unit,
              progressKind: progressKind ?? other.progressKind, cutoffDate: cutoffDate ?? other.cutoffDate,
              credentialCode: credentialCode ?? (excludingCredential ? nil : other.credentialCode),
              expiresAt: expiresAt ?? (excludingCredential ? nil : other.expiresAt),
              period: usablePeriod ?? other.usablePeriod ?? period ?? other.period, cardLast4: cardLast4 ?? other.cardLast4,
              rewardKind: rewardKind ?? other.rewardKind, payoutDeadline: payoutDeadline ?? other.payoutDeadline,
              evidenceQuote: evidenceQuote ?? other.evidenceQuote)
    }

    private var usablePeriod: String? {
        guard let key = period?.trimmingCharacters(in: .whitespacesAndNewlines),
              key == "one_time" || CalendarPlanner.periodBounds(for: key) != nil else { return nil }
        return key
    }

    private static func mentions(_ key: String, in text: String) -> Bool {
        if text.contains(key) { return true }
        guard let day = CalendarPlanner.periodBounds(for: key)?.start else { return false }
        let date = key.count == 7 ? "月" : "月0?\(day.day)日"
        return text.range(of: "(?<![0-9])0?\(day.month)" + date, options: .regularExpression) != nil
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
        let text = observation.block?.text ?? observation.source.rawText
        if let prior = usablePeriod, let next = other.usablePeriod, prior != next,
           Self.mentions(prior, in: text), Self.mentions(next, in: text) { return false }
        if category != .progress && category != .enrollment && category != .achievement {
            if let amount, let value = other.amount, abs(amount) != abs(value) { return false }
            if let old = expiresAt, let new = observation.expiry, old != new,
               Self.mentions(old, in: text), Self.mentions(new, in: text) { return false }
        }
        return true
    }
}

extension SourceRepository {
    struct Observation {
        var plan: FactPlan
        var evidence: EvidenceGuard.ResolvedFact
        var previous: ReceiptFact?
        var conflictingValue = false

        mutating func combine(_ other: FactPlan) {
            if let a = plan.fact.amount, let b = other.fact.amount, abs(a) != abs(b) { conflictingValue = true }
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
    static func observations(_ plans: [FactPlan], source: SourceRecord, in db: Database) throws
        -> (ordered: [Observation], pairings: [[String]: RewardMetadata.VoucherGroup]) {
        guard !plans.isEmpty else { return ([], [:]) }
        let stored = try ReceiptFact.filter(Column("source_id") == source.id).order(Column("id")).fetchAll(db)
        var result: [Observation] = []
        var byCode: [String: [Int]] = [:]
        let inputs = plans.map { ($0, EvidenceGuard.ResolvedFact($0.fact, source: source)) }
            .sorted { (priority($0.1), $0.1.key) < (priority($1.1), $1.1.key) }
        for (plan, input) in inputs {
            guard (input.item.polarity != .negatedOrFailed || input.isCashCreditReversal), input.hasValidQuote else { continue }
            // No suggestion may change an existing unit unless it passes the same personal
            // delivery gate as a new grant. A quote alone does not establish authority.
            if input.item.category == .awardDelivered, input.code != nil {
                guard case .grantEntitlements = EvidenceGuard.validate(input, match: .unresolved([])) else { continue }
            }
            let isPointsOrMiles = input.item.unit == .miles || input.item.unit == .points
            let batch = input.item.category == .awardDelivered
                && !input.isCashCreditReversal
                && input.reward != .cashCredit
                && input.code == nil
                && !isPointsOrMiles
            let count = batch ? max(1, input.item.quantity ?? 1) : 1
            let indices = input.code.map { byCode[$0, default: []] } ?? Array(result.indices)
            let slots = indices.filter { i in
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
                if let code = input.code { byCode[code, default: []].append(result.count) }
                result.append(Observation(plan: proposal, evidence: evidence))
            }
        }
        // Reserve exact identities for the entire batch first. A renamed sibling cannot
        // consume a dismissed row before that row's own observation is visited.
        var remaining = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
        for i in result.indices where result[i].evidence.code != nil || result[i].plan.fact.category != .awardDelivered {
            result[i].previous = remaining.removeValue(forKey: result[i].evidence.key)
        }
        var deferred = Set<Int>()
        var groups: [[String]: RewardMetadata.VoucherGroup] = [:]
        var assets: [String: EntitlementRecord] = [:]
        if !remaining.isEmpty, result.contains(where: { $0.previous == nil && $0.evidence.code != nil }) {
            let ids = Set(remaining.values.flatMap(\.entitlementIDs))
            let rows = try EntitlementRecord.fetchAll(db, keys: Array(ids))
            assets = Dictionary(uniqueKeysWithValues: WalletRepository.projectVoucherGroups(rows).map { ($0.id, $0) })
        }
        for i in result.indices where result[i].previous == nil && !remaining.isEmpty {
            let evidence = result[i].evidence, target = result[i].plan.target?.id
            let candidates = remaining.values.filter { $0.review.fact.matches(evidence, offset: $0.evidenceOffset) }
            let scoped = candidates.filter { row in
                guard let target else { return row.review.fact.campaignName == evidence.item.campaignName }
                return row.offerID == target || row.review.candidateOfferIds.contains(target)
            }
            let compatible = scoped.isEmpty ? candidates : scoped
            guard !compatible.isEmpty else { continue }
            let match: ReceiptFact?
            if let code = evidence.code, evidence.item.category == .awardDelivered,
               compatible.count > 1 || compatible.contains(where: {
                   $0.decision == .retired
                       || $0.entitlementIDs.contains { assets[$0]?.voucherView != nil || assets[$0]?.deletedAt != nil }
               }) {
                match = matchVoucher(code, expiry: evidence.expiry, among: compatible, assets: assets, groups: &groups)
                if let match, match.entitlementIDs.contains(where: { assets[$0]?.voucherView != nil }) {
                    // Keep independent fields on the original fact, never the user's chosen code or its date.
                    let fields = match.review.fact.fillingMissing(from: evidence.item, excludingCredential: true)
                    result[i].evidence = EvidenceGuard.ResolvedFact(fields, source: source)
                }
            } else if compatible.count == 1 { match = compatible[0] }
            else {
                let precise = compatible.filter { $0.evidenceOffset == evidence.offset && $0.review.fact.expiresAt == evidence.expiry }
                if let exact = compatible.first(where: { $0.id == evidence.key }) { match = exact }
                else if precise.count == 1 { match = precise[0] }
                else if compatible.allSatisfy({ $0.review.fact == compatible[0].review.fact && $0.decision == compatible[0].decision &&
                    $0.review.selections == compatible[0].review.selections && $0.holdingID == compatible[0].holdingID &&
                    $0.periodKey == compatible[0].periodKey && $0.offerID == compatible[0].offerID }) {
                    match = compatible.min { $0.id < $1.id }
                } else { match = nil }
            }
            guard let match else { deferred.insert(i); continue }
            result[i].previous = remaining.removeValue(forKey: match.id)
            result[i].evidence.key = match.id
        }
        let resolved = result.indices.filter { !deferred.contains($0) }.map { result[$0] }
        let ordered = resolved.filter { $0.plan.fact.category == .enrollment } + resolved.filter { $0.plan.fact.category != .enrollment }
        return (ordered, groups)
    }

    private static func priority(_ evidence: EvidenceGuard.ResolvedFact) -> Int {
        if evidence.code != nil { return 0 }
        return evidence.offset != nil || evidence.expiry != nil ? 1 : 2
    }

    /// A quantity establishes inventory, not which of the anonymous units was consumed.
    private static func matchVoucher(
        _ code: String, expiry: String?, among facts: [ReceiptFact], assets: [String: EntitlementRecord],
        groups: inout [[String]: RewardMetadata.VoucherGroup]
    ) -> ReceiptFact? {
        let rows = facts.flatMap(\.entitlementIDs).compactMap { assets[$0] }
        let activeRows = rows.filter { $0.deletedAt == nil }
        if activeRows.contains(where: { $0.rewardMetadata.voucherGroup?.retiredCodeSet.contains(code) == true }) {
            return nil
        }
        let assignedRows = activeRows.filter { $0.credentialCode == code }
        if let assigned = assignedRows.first {
            guard assignedRows.count == 1 else { return nil }
            if let members = assigned.voucherView?.members {
                groups[members, default: .init(members: members)].observe(code, expiry: expiry)
            }
            return facts.first { $0.entitlementIDs.contains(assigned.id) }
        }
        let unassigned = activeRows.filter { $0.credentialCode == nil }
        let ids = Set(unassigned.map(\.id))
        let hasDeletedOrRetiredUnit = rows.contains(where: { $0.deletedAt != nil })
            || facts.contains(where: { $0.decision == .retired })
            || facts.contains(where: {
                $0.decision == .applied && ($0.entitlementIDs.isEmpty || $0.entitlementIDs.contains { assets[$0] == nil })
            })
        let options = facts.filter { $0.entitlementIDs.isEmpty || !ids.isDisjoint(with: $0.entitlementIDs) }
        let activeOptions = options.filter { $0.decision != .retired }
        guard let first = activeOptions.first else { return nil }
        let equivalent = !hasDeletedOrRetiredUnit
            && options.count == activeOptions.count
            && activeOptions.allSatisfy { $0.decision == first.decision && $0.offerID == first.offerID &&
                $0.periodKey == first.periodKey && $0.holdingID == first.holdingID && $0.review.fact == first.review.fact &&
                $0.review.selections == first.review.selections }
            && unassigned.allSatisfy {
                $0.state == unassigned.first?.state && $0.expiresAt == unassigned.first?.expiresAt &&
                $0.logs == unassigned.first?.logs && $0.voucherView == nil
            }
        if equivalent { return activeOptions.min { $0.id < $1.id } }
        guard !ids.isEmpty, activeOptions.allSatisfy({ $0.decision == .applied }) else { return nil }
        let members = unassigned.first?.voucherView?.members ?? ids.sorted()
        var group = groups[members, default: .init(members: members)]
        if hasDeletedOrRetiredUnit {
            group.hadUnassignedDeletion = true
        }
        group.observe(code, expiry: expiry)
        groups[members] = group
        return nil
    }
}
