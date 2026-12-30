import CryptoKit
import Foundation

// MARK: - EvidenceGuard Outcomes

public enum GuardedFactDecision: Equatable, Sendable {
    case appendCommunityEvidence(OfferEvidence)
    case confirmEnrollment
    case recordProgress(ProgressSnapshot)
    case grantEntitlements(records: [EntitlementRecord])
    case appendEntitlementLog(entitlementIssuer: String, canonicalIssuer: String, entry: EntitlementLogEntry)
    case appendTargetedEntitlementLog(entitlementId: String, entry: EntitlementLogEntry)
    case queueAmbiguousPendingFact(PendingFactItem)
    case rejected(reason: String)
}

public enum GuardedPosterCodeDecision: Equatable, Sendable {
    case accepted(OfferEntry)
    case rejected(reason: String)
}

/// Deterministic validation gate standing between every AI-originated proposal and SQLite persistence.
public enum EvidenceGuard {
    private static let reservationOrNonUsageIndicators = [
        "预约", "预订", "预定",
        "核销失败", "扣减失败", "使用失败", "尚未使用", "未实际核销",
        "邀请评价", "服务评价",
        "核销码", "核销券码", "核销凭证", "核销二维码",
        "待核销", "未核销", "尚未核销", "暂未核销",
        "到店核销", "扫码核销", "凭码核销", "现场核销", "出示核销",
        "未扣减", "尚未扣减", "暂未扣减", "不扣减", "免扣减", "未扣除", "不扣除",
        "未使用", "暂未使用", "待使用",
    ]

    private static let reservationSummaryIndicators = [
        "预约", "预订", "邀请评价", "服务评价",
        "核销码", "待核销", "未核销", "未扣减", "未使用", "待使用",
    ]

    private static let expiryNoticeCues = [
        "到期", "过期", "清零", "失效",
    ]

    private static func hasExplicitExpiryCue(in text: String) -> Bool {
        expiryNoticeCues.contains(where: { text.contains($0) })
    }

    private static let completedUsageRegex = try! NSRegularExpression(
        pattern: "(?:(?:已(?:经)?(?:成功|完成|自动|为您|帮您)?(?:成功|完成)?|已完成|本次(?:已)?|另(?:已)?)(?:核销|扣减|扣除|使用|消耗)|已(?:从|在|于)[^，,。；;！!？?\\n]{1,16}(?:扣减|扣除|核销|使用)|(?:核销|扣减|扣除|使用)(?:成功|完成))"
    )

    /// An abstention is not a selection, even if there was only one candidate.
    public enum OfferMatch {
        case selected(String)
        case unresolved([String])
    }

    public static func stableFactKey(for item: FactReadItem, source: SourceRecord) -> String {
        ResolvedFact(item, source: source).key
    }

    /// Interpret the source once, before checking either the local decision or its ledger effect.
    struct ResolvedFact {
        let source: SourceRecord
        let item: FactReadItem
        let anchor: String
        let block: SourceBlock?
        let campaign: String
        let period: String?
        let amount: ScaledQuantity?
        let cutoff: CivilDate?
        let expiry: String?
        let progress: ProgressKind?
        let reward: RewardKind?
        let code: String?
        let payout: (officialDeadline: String?, estimatedDate: String?)
        let offset: Int?
        var hasValidQuote: Bool {
            guard let quote = item.evidenceQuote, !quote.isEmpty else { return true }
            return block?.text.contains(quote) == true
        }
        var isCashCreditReversal: Bool {
            guard item.polarity == .negatedOrFailed,
                  item.category == .awardDelivered,
                  let amt = amount, amt.minorUnits > 0,
                  code == nil,
                  reward == .cashCredit || reward == nil else {
                return false
            }
            let text = block?.text ?? source.rawText
            return EvidenceGuard.cashCreditReversalIndicators.contains(where: { text.contains($0) })
        }
        let actionText: String
        var key: String

        init(_ item: FactReadItem, source: SourceRecord) {
            self.source = source
            self.item = item
            let anchor = item.src.trimmingCharacters(in: .whitespacesAndNewlines)
            self.anchor = anchor
            block = source.evidenceBlocks.first { $0.id == anchor }
            let original = block?.text ?? source.rawText
            let location = actionLocation(item, in: original)
            offset = location.offset
            // Location is not the context for interpreting adjacent qualifiers, dates or negations.
            actionText = location.text
            let text = original
            let trimmed = item.credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines)
            code = trimmed.flatMap { $0.isEmpty ? nil : $0 }
            progress = [.progress, .achievement].contains(item.category) ? resolveProgressKind(for: item, blockText: location.text) : nil
            reward = [.awardPromised, .claimUnlocked, .awardDelivered].contains(item.category)
                ? resolveRewardKind(for: item, code: code, blockText: location.text) : nil
            payout = item.category == .awardPromised ? resolvePromisedPayoutDates(for: item, blockText: text) : (nil, nil)
            campaign = item.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            period = item.period.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            amount = if let value = item.amount, value.isFinite, let unit = item.unit {
                ScaledQuantity(double: abs(value), unit: unit)
            } else { nil }
            cutoff = progress == nil ? nil : clampFutureCutoff(rawCutoff: item.cutoffDate,
                receivedDate: ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone))
            expiry = item.category == .awardPromised || reward == .cashCredit && item.category == .awardDelivered
                ? nil : normalizedDateString(item.expiresAt)

            // Identity depends on resolved evidence, never on free-form wording or a proposed match.
            let quantity = max(item.quantity ?? 1, 1)
            let amountKey = amount.map { "\($0.minorUnits):\($0.unit.rawValue)" } ?? ""
            let payoutKey = payout.officialDeadline ?? payout.estimatedDate ?? ""
            let parts: [String] = [
                IssuerRegistry.canonicalKey(for: item.issuer), item.category.rawValue,
                item.category == .awardPromised ? "promised" : item.polarity.rawValue,
                normalizeMatchText(campaign), period ?? "",
                amountKey, progress?.rawValue ?? "", cutoff?.isoString ?? "", code ?? "", expiry ?? "", payoutKey,
                reward?.rawValue ?? "", item.cardLast4?.filter(\.isNumber) ?? "", quantity > 1 ? String(quantity) : ""
            ]
            let located = offset.map { parts + ["at:\($0)"] } ?? parts
            let digest = SHA256.hash(data: Data(CoreJSON.encode(located).utf8))
            let fingerprint = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            key = "\(source.id):\(anchor):\(item.category.rawValue):\(fingerprint)"
        }
    }

    /// An excerpt can locate a repeated action or a numbered unit. A single verb may still
    /// describe more than one unit or period; its location alone is not an identity.
    private static func actionLocation(_ item: FactReadItem, in text: String) -> (offset: Int?, text: String) {
        if item.category.isPoolReceipt {
            return poolActionLocation(item, in: text)
        }
        let pattern: Regex<Substring>
        switch item.category {
        case .progress, .achievement: pattern = /新增|累计|还差|已达标/
        case .enrollment: pattern = /报名成功|已报名|成功报名|登记成功/
        case .awardDelivered:
            if let quote = item.evidenceQuote, !quote.isEmpty, let unit = quote.firstMatch(of: /第[一二三四五六七八九十0-9]+张/),
               let position = text.range(of: unit.output), text.ranges(of: unit.output).count == 1 {
                return (text.utf8.distance(from: text.startIndex, to: position.lowerBound), quote)
            }
            pattern = /已发放|已到账|已入账|已发券|获赠/
        case .awardPromised: pattern = /发放|到账/
        case .claimUnlocked: pattern = /可领取|待领取|可申领/
        default: return (nil, text)
        }
        let verbs = text.ranges(of: pattern)
        let quote = (item.evidenceQuote ?? item.summary).trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpts = quote.isEmpty ? [] : text.ranges(of: quote)
        let repeated = verbs.count > 1
        let hits = verbs.filter { verb in excerpts.count == 1 && excerpts[0].overlaps(verb) }
        let verb = repeated ? (hits.count == 1 ? hits.first : nil) : verbs.first
        guard let verb else { return (nil, text) }
        let offset = repeated ? text.utf8.distance(from: text.startIndex, to: verb.lowerBound) : nil
        guard item.category == .enrollment || repeated else { return (offset, text) }
        let parts = text.split(whereSeparator: { "，,；;。！？!?\n\r".contains($0) })
        let clause = parts.first { $0.startIndex <= verb.lowerBound && verb.upperBound <= $0.endIndex }
        return (offset, clause.map(String.init) ?? text)
    }

    /// Checks whether an allowance pool's configured rolling rule, active buckets, and active logs
    /// are all unit-compatible with `unit`, preventing empty rolling pools from absorbing wrong-unit SMS debits.
    static func poolAcceptsUnit(_ unit: MeasureUnit, pool: EntitlementRecord) -> Bool {
        if let ruleUnit = pool.rewardMetadata.rollingExpiryRule?.unit, ruleUnit != unit {
            return false
        }
        if pool.bucketsJSON != "[]" {
            let incompatibleBucket = pool.buckets.contains {
                $0.kind == .redeemableExpiry && $0.quantity.minorUnits > 0 && $0.quantity.unit != unit
            }
            if incompatibleBucket {
                return false
            }
        }
        return pool.logs.allSatisfy { $0.deletedAt != nil || $0.unit == unit }
    }

    /// Conservatively resolves active allowance-pool candidates for a `.usage` or `.balanceCheckpoint` fact.
    /// Returned candidates are always sorted by stable `EntitlementRecord.id` so behavior never depends on repository order.
    public static func resolveAllowancePoolCandidates(
        for item: FactReadItem,
        source: SourceRecord,
        anchor: String,
        candidateEntitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = []
    ) -> [EntitlementRecord] {
        let canonicalIssuer = IssuerRegistry.canonicalName(for: item.issuer)
        guard !canonicalIssuer.isEmpty else { return [] }

        let activeHoldingIds = Set(holdings.filter(\.active).map(\.id))
        var candidates = candidateEntitlements
            .filter { ent in
                guard ent.deletedAt == nil,
                      ent.family == .allowancePool,
                      ent.state == .available,
                      !ent.isFormerlyLimitedAllowancePool,
                      IssuerRegistry.canonicalName(for: ent.issuer) == canonicalIssuer else {
                    return false
                }
                if !holdings.isEmpty, !ent.linkedHoldingIds.isEmpty,
                   activeHoldingIds.isDisjoint(with: ent.linkedHoldingIds) {
                    return false
                }
                return true
            }
            .sorted { $0.id < $1.id }

        // Never pick an incompatible unit, even if the bank has only one pool.
        if let unit = item.unit {
            candidates = candidates.filter { Self.poolAcceptsUnit(unit, pool: $0) }
        }
        let compatible = candidates
        guard !compatible.isEmpty else { return [] }

        // 1. Lock onto the corresponding action clause before identifying card and service evidence.
        //    When a block contains multiple independent usage or balance actions, a verbatim excerpt
        //    narrows card/service resolution to that single clause rather than merging sibling actions.
        let blockText = source.blocksJSON == "[]"
            ? source.rawText
            : (source.evidenceBlocks.first(where: { $0.id == anchor })?.text ?? source.rawText)
        let scope = poolActionScope(item, in: blockText)
        let locatedClause: String? = scope.offset != nil ? scope.clauses.first : nil
        let actionClauses = scope.clauses
        let evidenceHaystack = normalizeMatchText(actionClauses.joined(separator: " "))

        // 2. Evaluate cardLast4 evidence independently within the resolved action scope:
        //    customer-wide unlinked pools remain eligible, while pools linked exclusively to other cards
        //    (including unrecognized cardLast4) are excluded.
        let clauseCardTails = Array(Set(actionClauses.compactMap { cardTailCue(in: $0) })).sorted()
        let effectiveCardDigits: String?
        if let rawLast4 = item.cardLast4 {
            let digits = rawLast4.filter(\.isNumber)
            if digits.count == 4 {
                if locatedClause != nil,
                   clauseCardTails.count == 1,
                   clauseCardTails[0] != digits,
                   blockText.contains(digits),
                   !evidenceHaystack.contains(digits) {
                    effectiveCardDigits = clauseCardTails[0]
                } else {
                    effectiveCardDigits = digits
                }
            } else {
                effectiveCardDigits = clauseCardTails.count == 1 ? clauseCardTails[0] : nil
            }
        } else {
            effectiveCardDigits = clauseCardTails.count == 1 ? clauseCardTails[0] : nil
        }

        let cardCandidates: [EntitlementRecord]?
        if let digits = effectiveCardDigits {
            let knownIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: item.issuer)
            let expectedNetwork: CardNetwork? = knownIssuer?.domain == .cardNetwork
                ? CardNetwork(rawValue: knownIssuer!.key)
                : nil
            let linkedHoldingIds = Set(compatible.flatMap(\.linkedHoldingIds))
            let matchingHoldingIds = Set(
                holdings
                    .filter { holding in
                        guard holding.active, holding.last4?.filter(\.isNumber) == digits else {
                            return false
                        }
                        if IssuerRegistry.canonicalName(for: holding.institution) == canonicalIssuer {
                            return true
                        }
                        let isLinked = linkedHoldingIds.contains(holding.id)
                        if let expectedNetwork {
                            if let holdingNetwork = holding.network {
                                return holdingNetwork == expectedNetwork
                            }
                            return isLinked
                        }
                        if knownIssuer?.domain == .bank {
                            return false
                        }
                        return isLinked
                    }
                    .map(\.id)
            )
            cardCandidates = compatible.filter { pool in
                pool.isUnrestrictedAllowancePool || !matchingHoldingIds.isDisjoint(with: pool.linkedHoldingIds)
            }
        } else {
            cardCandidates = nil
        }

        // 3. Evaluate explicit title / campaignName evidence only within the resolved action clauses
        //    (never ads, balance notes, sibling actions, or future tense).
        let fullTitleMatches = compatible.filter { pool in
            let titleNorm = normalizeMatchText(pool.title)
            return titleNorm.count >= 2 && evidenceHaystack.contains(titleNorm)
        }
        let rawCampaign = item.campaignName.map(normalizeMatchText) ?? ""
        let explicitCampaign = (!rawCampaign.isEmpty && !actionClauses.isEmpty
            && !evidenceHaystack.contains(rawCampaign) && normalizeMatchText(blockText).contains(rawCampaign))
            ? "" : rawCampaign
        let campaignMatches: [EntitlementRecord]
        if explicitCampaign.count >= 2 {
            campaignMatches = compatible.filter { pool in
                let titleNorm = normalizeMatchText(pool.title)
                return titleNorm.count >= 2 && (titleNorm.contains(explicitCampaign) || explicitCampaign.contains(titleNorm))
            }
        } else {
            campaignMatches = []
        }

        // An explicitly named service that matches no tracked pool is an empty match ([]),
        // never a fallback to bank-only or card-only auto-debit (nil).
        // Another service may be advertised in the same block. Its title cannot override the named debit.
        if !explicitCampaign.isEmpty && campaignMatches.isEmpty { return [] }
        let serviceCandidates: [EntitlementRecord]?
        if !fullTitleMatches.isEmpty && !campaignMatches.isEmpty {
            let overlap = fullTitleMatches.filter { campaignMatches.contains($0) }
            serviceCandidates = overlap.isEmpty
                ? Array(Set(fullTitleMatches + campaignMatches)).sorted { $0.id < $1.id }
                : overlap
        } else if !fullTitleMatches.isEmpty {
            serviceCandidates = fullTitleMatches
        } else if !campaignMatches.isEmpty {
            serviceCandidates = campaignMatches
        } else {
            serviceCandidates = nil
        }

        // 4. Reconcile card and service evidence without letting one silently drop conflicting evidence.
        switch (cardCandidates, serviceCandidates) {
        case (nil, nil):
            return compatible
        case (nil, let service?):
            return service
        case (let card?, nil):
            return card
        case (let card?, let service?):
            let intersection = card.filter { service.contains($0) }
            if !intersection.isEmpty {
                return intersection
            }
            if card.isEmpty || service.isEmpty {
                return []
            }
            return Array(Set(card + service)).sorted { $0.id < $1.id }
        }
    }

    /// Routes an already-validated `.usage` or `.balanceCheckpoint` log entry against candidate allowance pools.
    static func routeValidatedEntitlementLog(
        for item: FactReadItem,
        source: SourceRecord,
        anchor: String,
        entry: EntitlementLogEntry,
        candidateEntitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = []
    ) -> GuardedFactDecision {
        let matched = resolveAllowancePoolCandidates(
            for: item, source: source, anchor: anchor,
            candidateEntitlements: candidateEntitlements, holdings: holdings
        )
        guard !matched.isEmpty else { return .rejected(reason: "no_matching_allowance_pool") }
        if matched.count == 1 {
            return .appendTargetedEntitlementLog(entitlementId: matched[0].id, entry: entry)
        }
        return .queueAmbiguousPendingFact(
            PendingFactItem(
                id: entry.originKey ?? ResolvedFact(item, source: source).key,
                fact: item,
                candidateEntitlementIds: matched.map(\.id),
                createdAt: source.receivedAt
            )
        )
    }

    /// Validates a single 18-field `FactReadItem` against source authority, explicit-campaign gating,
    /// airline mileage boundaries, category-enforced arithmetic sign, negation/future-expectation safety,
    /// future-cutoff clamping, anchor integrity, and ambiguous multi-candidate (offer or pool) routing.
    public static func validateFact(
        _ item: FactReadItem,
        source: SourceRecord,
        match: OfferMatch = .unresolved([]),
        candidateEntitlements: [EntitlementRecord]? = nil,
        holdings: [HoldingRecord] = []
    ) -> GuardedFactDecision {
        validate(ResolvedFact(item, source: source), match: match, candidateEntitlements: candidateEntitlements, holdings: holdings)
    }

    static func validate(
        _ fact: ResolvedFact, match: OfferMatch,
        candidateEntitlements: [EntitlementRecord]? = nil, holdings: [HoldingRecord] = []
    ) -> GuardedFactDecision {
        let item = fact.item, source = fact.source, anchor = fact.anchor, matchedBlock = fact.block
        if !fact.hasValidQuote {
            return .rejected(reason: "unverified_evidence_quote")
        }
        guard !anchor.isEmpty,
              matchedBlock != nil || source.visionCodes.contains(where: { $0.id == anchor }) else {
            return .rejected(reason: "invalid_anchor:\(anchor)")
        }

        // 2. Source authority: wx_group may ONLY emit attributed community reports, never personal confirmed mutations.
        if item.category == .communityReport || item.polarity == .attributedOther {
            let speaker = source.kind == .wxGroup ? (matchedBlock?.author ?? source.senderId) : matchedBlock?.author
            return .appendCommunityEvidence(
                OfferEvidence(
                    sourceId: source.id, blockId: anchor, kind: .community,
                    speaker: speaker, note: item.summary, observedAt: source.receivedAt
                )
            )
        }
        if source.kind == .wxGroup {
            return .rejected(reason: "wx_group_personal_mutation_blocked")
        }

        guard source.kind != .wxOfficial, matchedBlock?.quoted != true else {
            return .rejected(reason: "public_or_quoted_personal_mutation_blocked")
        }

        // 3. Negation & failure safety: negatedOrFailed can never confirm enrollment, achieve goals, or grant/debit,
        //    with one deterministic exception: confirmed cash-credit reversals/clawbacks (e.g. "刷卡金撤销10.00元").
        let blockText = matchedBlock?.text ?? source.rawText
        let isCashCreditReversal = fact.isCashCreditReversal
        if item.polarity == .negatedOrFailed && !isCashCreditReversal {
            return .rejected(reason: "negated_or_failed_no_positive_mutation")
        }

        // 4. Airline mileage SMS boundary: flight mileage credit/redemption/balance SMS never mutate airline accounts,
        //    except explicit expiring-mileage notices carrying a concrete expiry date and positive amount.
        let isExplicitMileageExpiryNotice = item.category == .awardDelivered
            && fact.expiry != nil
            && (fact.amount?.minorUnits ?? 0) > 0
            && Self.hasExplicitExpiryCue(in: blockText)
        if (item.unit == .miles || IssuerRegistry.isAirline(issuer: item.issuer)),
           [.usage, .balanceCheckpoint, .awardDelivered].contains(item.category),
           item.unit == .miles || item.summary.contains("里程"),
           !isExplicitMileageExpiryNotice {
            return .rejected(reason: "airline_mileage_sms_excluded")
        }

        // 5. Reservation vs. usage check: reservations, redemption codes, future instructions,
        //    negated usage clauses, and rating invites never debit logs_json unless completed usage is proven in source text.
        if item.category == .usage,
           (reservationOrNonUsageIndicators.contains(where: { blockText.contains($0) })
                || reservationSummaryIndicators.contains(where: { item.summary.contains($0) })),
           !hasConfirmedUsageEvidence(in: blockText) {
            return .rejected(reason: "service_reservation_not_usage")
        }

        let stableKey = fact.key
        let campaign = fact.campaign
        let selected: String?
        switch match {
        case .selected(let id): selected = id
        case .unresolved(let ids):
            // A confirmed, unnamed grant exists independently of any promotional candidate.
            if !ids.isEmpty, !campaign.isEmpty, !item.category.isPoolReceipt,
               item.polarity == .confirmed || item.category == .awardPromised {
                return .queueAmbiguousPendingFact(.init(id: stableKey, fact: item,
                    candidateOfferIds: Set(ids).sorted(), createdAt: source.receivedAt))
            }
            selected = nil
        }

        // 6. Campaign-bound mutations: enrollment, progress, achievement require explicit `campaignName != nil` and confirmed polarity.
        switch item.category {
        case .enrollment, .progress, .achievement:
            guard !campaign.isEmpty else {
                return .rejected(reason: "missing_explicit_campaign_name")
            }
            guard item.polarity == .confirmed else {
                return .rejected(reason: "\(item.category.rawValue)_not_confirmed")
            }
            guard selected != nil else {
                return .rejected(reason: "no_matched_campaign_offer")
            }

            if item.category == .enrollment {
                return .confirmEnrollment
            }

            let snapshot = ProgressSnapshot(
                originKey: stableKey,
                label: item.summary,
                value: fact.amount,
                progressKind: fact.progress ?? .total,
                cutoffDate: fact.cutoff,
                origin: .official,
                sourceId: source.id,
                sourceBlock: anchor,
                createdAt: source.receivedAt
            )
            return .recordProgress(snapshot)

        case .awardPromised, .claimUnlocked, .awardDelivered:
            // Payout stage separation:
            // promised -> .promised (with explicit official payout deadline only),
            // claim_unlocked -> .claimable,
            // delivered -> .credited for settled cash credits (and signed negative reversals), .available for redeemable vouchers.
            if (item.category == .awardDelivered || item.category == .claimUnlocked)
                && item.polarity != .confirmed
                && !isCashCreditReversal {
                return .rejected(reason: "\(item.category.rawValue)_requires_confirmed_polarity")
            }
            if item.category == .claimUnlocked && isNonRewardClaimMarketing(blockText: blockText, summary: item.summary) {
                return .rejected(reason: "non_reward_upgrade_or_giftcard_binding_notice")
            }
            let code = fact.code
            if (item.rewardKind == .cashCredit || isCashCreditReversal) && code != nil {
                return .rejected(reason: "ambiguous_cash_credit_with_credential_code")
            }

            let cash = isCashCreditReversal || fact.reward == .cashCredit
            let state: EntitlementState
            let family: WalletFamily
            switch item.category {
            case .awardPromised:
                state = .promised
                family = cash ? .recurringClaimRight : .voucherInstance
            case .claimUnlocked:
                state = .claimable
                family = .recurringClaimRight
            default:
                state = cash ? .credited : .available
                family = cash ? .recurringClaimRight : .voucherInstance
            }
            let effectiveCode = state == .available ? code : nil
            let isPointsOrMilesBatch = item.unit == .miles || item.unit == .points
            let count = (cash || effectiveCode != nil || isPointsOrMilesBatch) ? 1 : max(1, item.quantity ?? 1)
            let signedAmount: ScaledQuantity? = fact.amount.map { qty in
                isCashCreditReversal
                    ? ScaledQuantity(minorUnits: -abs(qty.minorUnits), unit: qty.unit)
                    : qty
            }
            let rewardMetadata = RewardMetadata(
                rewardKind: isCashCreditReversal ? .cashCredit : fact.reward,
                amountMinorUnits: signedAmount?.minorUnits,
                amountUnit: signedAmount?.unit,
                estimatedPayoutDate: fact.payout.estimatedDate
            )
            let valueText: String = {
                guard let qty = fact.amount else { return item.summary }
                if isCashCreditReversal {
                    let absQty = ScaledQuantity(minorUnits: abs(qty.minorUnits), unit: qty.unit)
                    return "-\(absQty.formattedString)"
                }
                return qty.formattedString
            }()
            let records = (0..<count).map { index in
                EntitlementRecord(
                    originKey: "\(stableKey):\(index)",
                    family: family,
                    issuer: item.issuer,
                    title: campaign.isEmpty ? item.summary : (isCashCreditReversal ? "冲回 · \(campaign)" : campaign),
                    valueDisplay: valueText,
                    credentialCode: effectiveCode,
                    linkedOfferId: selected,
                    periodKey: fact.period,
                    issuanceBatchId: "\(source.id):\(anchor)",
                    expiresAt: isCashCreditReversal ? nil : fact.expiry,
                    expectedPayoutDeadline: fact.payout.officialDeadline,
                    rewardMetadata: rewardMetadata.isEmpty ? nil : rewardMetadata,
                    state: state,
                    sourceIds: [source.id],
                    createdAt: source.receivedAt
                )
            }
            return .grantEntitlements(records: records)

        case .usage, .balanceCheckpoint:
            guard item.polarity == .confirmed else {
                return .rejected(reason: "usage_or_checkpoint_requires_confirmed_polarity")
            }
            guard let rawAmount = item.amount, rawAmount.isFinite, let unit = item.unit else {
                return .rejected(reason: "missing_amount_or_unit")
            }
            // Deterministic sign enforcement in Swift: never trust LLM's arithmetic sign!
            let quantity = ScaledQuantity(double: abs(rawAmount), unit: unit)
            guard Decimal(string: String(abs(rawAmount))) == quantity.decimalValue else {
                return .rejected(reason: "amount_not_representable_at_scale_two")
            }
            let absMinor = quantity.minorUnits
            let logKind: EntitlementLogKind
            let signedMinor: Int64
            if item.category == .usage {
                guard absMinor > 0 else {
                    return .rejected(reason: "non_positive_usage_amount")
                }
                logKind = .use
                signedMinor = -absMinor
            } else {
                logKind = .balanceCheckpoint
                signedMinor = absMinor
            }
            let entry = EntitlementLogEntry(
                originKey: stableKey,
                kind: logKind,
                deltaMinorUnits: signedMinor,
                unit: unit,
                effectiveAt: source.receivedAt,
                origin: .official,
                sourceId: source.id,
                sourceBlock: anchor,
                createdAt: source.receivedAt
            )
            let canonicalIssuer = IssuerRegistry.canonicalName(for: item.issuer)

            if let candidateEntitlements {
                return routeValidatedEntitlementLog(
                    for: item,
                    source: source,
                    anchor: anchor,
                    entry: entry,
                    candidateEntitlements: candidateEntitlements,
                    holdings: holdings
                )
            }

            return .appendEntitlementLog(
                entitlementIssuer: item.issuer,
                canonicalIssuer: canonicalIssuer,
                entry: entry
            )

        case .communityReport:
            return .rejected(reason: "unreachable_community_report")
        }
    }

    /// Validates a Vision poster `QR#` attribution before admitting it into `offers.entries_json`.
    public static func validatePosterCode(
        _ attribution: PosterCodeAttribution,
        source: SourceRecord
    ) -> GuardedPosterCodeDecision {
        guard let region = source.visionCodes.first(where: { $0.id == attribution.qrId }) else {
            return .rejected(reason: "unknown_qr_anchor:\(attribution.qrId)")
        }
        let owner = attribution.ownerOffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty, owner.uppercased() != "NONE" else {
            return .rejected(reason: "ambiguous_owner_none")
        }
        if attribution.purpose.isBlockedFromEntries {
            return .rejected(reason: "non_action_qr_purpose:\(attribution.purpose.rawValue)")
        }
        if attribution.isPrimaryAction && !attribution.purpose.isActionablePrimary {
            return .rejected(reason: "invalid_primary_action_purpose:\(attribution.purpose.rawValue)")
        }
        let payload = region.payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else {
            return .rejected(reason: "empty_qr_payload")
        }
        let kind: EntryKind = (payload.lowercased().hasPrefix("http://") || payload.lowercased().hasPrefix("https://"))
            ? .url
            : .passphrase
        let label = "海报\(attribution.purpose.rawValue)二维码"
        return .accepted(
            OfferEntry(
                label: label,
                kind: kind,
                value: kind == .url ? EntryNormalizer.normalizeURL(payload) : payload,
                purpose: attribution.purpose,
                fromPoster: true,
                sourceId: source.id
            )
        )
    }

    /// Clamps any `cutoffDate` strictly later than `source.receivedAt`'s civil date to `nil`.
    public static func clampFutureCutoff(rawCutoff: String?, receivedDate: CivilDate?) -> CivilDate? {
        guard let rawCutoff, let parsed = CivilDate(isoString: rawCutoff) else { return nil }
        if let receivedDate, parsed > receivedDate {
            return nil
        }
        return parsed
    }

    private static let voucherRewardIndicators = [
        "代金券", "优惠券", "立减金", "消费券", "满减券", "兑换券", "体验券", "折扣券",
        "券码", "卡券", "礼品卡", "元券", "张券", "券", "voucher", "coupon",
    ]

    private static let cashCreditReversalIndicators = [
        "刷卡金撤销", "返现撤销", "返现扣回", "返现退回", "刷卡金退回", "刷卡金扣回", "立返金撤销", "返现冲回", "刷卡金冲回",
    ]

    private static let cashCreditRewardIndicators = [
        "现金返还", "返现", "现金奖励", "现金到账", "账单返还", "账单抵扣", "抵扣账单",
        "退回账单", "已入信用卡", "入信用卡账户", "入账信用卡", "入账至卡", "入账至账户",
        "打入银行卡", "打入账户", "打入余额", "返还至信用卡", "返还至账户", "返还到账",
        "cashback", "cash credit", "statement credit",
    ]

    private static let explicitLatestPayoutIndicators = [
        "最迟", "最晚", "不晚于", "截止发放", "发放截止",
        "前发放", "前到账", "前入账", "前返还", "前发奖",
        "之前发放", "之前到账", "之前入账", "之前返还",
        "latest payout", "no later than", "by deadline",
    ]

    private static let estimatedPayoutIndicators = [
        "预计", "大约", "大概", "预估", "预期", "左右", "前后", "参考",
        "estimated", "approx", "around",
    ]

    private static func resolveProgressKind(for item: FactReadItem, blockText: String) -> ProgressKind {
        if item.category == .achievement {
            return .achieved
        }
        if let explicit = item.progressKind {
            return explicit
        }
        let text = blockText
        if ["还差", "距达标", "距离达标", "尚差"].contains(where: { text.contains($0) }) {
            return .remainingGap
        }
        let hasDeltaCue = ["新增", "单笔", "本笔"].contains(where: { text.contains($0) })
        let hasCumulativeCue = ["累计", "共计", "总计", "截至"].contains(where: { text.contains($0) })
        if hasDeltaCue && !hasCumulativeCue {
            return .delta
        }
        return .total
    }

    private static func resolveRewardKind(for item: FactReadItem, code: String?, blockText: String) -> RewardKind? {
        if code != nil {
            return .voucher
        }
        if let explicit = item.rewardKind {
            return explicit
        }
        let combined = blockText.lowercased()
        if cashCreditRewardIndicators.contains(where: { combined.contains($0) }),
           ["已入账", "已到账", "已返现"].contains(where: { combined.contains($0) }),
           !["券已到账", "券已发放", "已发券"].contains(where: { combined.contains($0) }) { return .cashCredit }
        if voucherRewardIndicators.contains(where: { combined.contains($0) }) {
            return .voucher
        }
        if cashCreditRewardIndicators.contains(where: { combined.contains($0) }) {
            return .cashCredit
        }
        return nil
    }

    private static func resolvePromisedPayoutDates(
        for item: FactReadItem,
        blockText: String
    ) -> (officialDeadline: String?, estimatedDate: String?) {
        let explicitDate = normalizedDateString(item.payoutDeadline)
        let fallbackDate = normalizedDateString(item.expiresAt)
        guard let candidate = explicitDate ?? fallbackDate else {
            return (nil, nil)
        }

        let combined = blockText
        let clauseSeparators = CharacterSet(charactersIn: "，,。；;！!？?\n\r")
        let clauses = combined.components(separatedBy: clauseSeparators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        let hasUnqualifiedOfficialClause = clauses.contains { clause in
            explicitLatestPayoutIndicators.contains(where: { clause.contains($0) })
                && !estimatedPayoutIndicators.contains(where: { clause.contains($0) })
        }
        let hasEstimateClause = clauses.contains { clause in
            estimatedPayoutIndicators.contains(where: { clause.contains($0) })
        }

        if explicitDate != nil {
            if hasUnqualifiedOfficialClause || !hasEstimateClause {
                return (candidate, nil)
            }
            return (nil, candidate)
        }

        // Only promote `expiresAt` on `award_promised` when source text explicitly states an official latest payout deadline.
        if hasUnqualifiedOfficialClause {
            return (candidate, nil)
        }
        return (nil, candidate)
    }

    private static func normalizedDateString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let civil = CivilDate(isoString: trimmed) {
            return civil.isoString
        }
        if ISO8601Timestamp.date(from: trimmed) != nil {
            return trimmed
        }
        return nil
    }

    private struct ClauseSpan {
        let text: String
        let range: Range<String.Index>
    }

    private struct ConfirmedUsageSpan {
        let text: String
        let range: Range<String.Index>
        let verbRange: Range<String.Index>
        let verbCore: String
    }

    private static let poolRestatementPrefixes = ["本次", "此次", "本笔"]
    private static let poolCumulativeIndicators = ["累计", "共计", "总计"]
    private static let usageClauseStartBlockers = ["如", "若", "当", "凡", "请", "凭", "待", "未", "不", "将", "可", "需", "须"]
    private static let usagePrefixMultiCharBlockers = [
        "如果", "假如", "倘若", "一旦", "尚未", "暂未",
        "不会", "不可", "不能", "不予", "无需", "未曾",
        "将会", "将要", "即将", "需要", "可以",
        "请凭", "请于", "请到", "请出示", "请扫码",
        "到店", "出示", "扫码", "前往", "逾期", "免扣",
    ]
    private static let usageImmediatePrefixBlockers = ["未", "不", "非", "免", "如", "若", "将", "待", "可", "需", "须", "请", "凭"]
    private static let usageSuffixBlockers = [
        "码", "券码", "凭证", "二维码", "规则", "说明", "方式", "流程", "指南", "提醒", "失败",
        "后", "前", "时", "之际", "之时", "之后", "之前", "以后", "以前",
        "不可", "不能", "无法", "不予", "不支持", "不退", "不享", "则", "即", "将", "可", "请",
    ]
    private static let usageVerbCores = ["核销", "扣减", "扣除", "使用", "消耗"]
    private static let balanceClauseCues = ["剩余", "余额", "还剩", "可用", "remaining", "balance"]
    private static let balanceClauseBlockers = ["加赠", "限时", "优惠", "活动", "赠送", "下月", "预计"]
    private static let balanceClauseStartBlockers = ["如", "若", "将", "可", "请"]

    /// Locates an independent usage or balance-checkpoint clause within `text` and returns the resolved action clauses in one pass.
    /// Balance notes, quota limits, and restatements ("本次已使用1次") cannot fabricate a second debit;
    /// distinct dated, card-scoped, multi-quantity, or repeated-verb actions still separate cleanly.
    private static func poolActionScope(_ item: FactReadItem, in text: String) -> (offset: Int?, clauses: [String]) {
        func uniqueExcerptRange() -> Range<String.Index>? {
            let quote = (item.evidenceQuote ?? item.summary).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !quote.isEmpty else { return nil }
            let excerpts = text.ranges(of: quote)
            return excerpts.count == 1 ? excerpts.first : nil
        }

        switch item.category {
        case .usage:
            let spans = confirmedUsageClauseSpans(in: text)
            let nonCumulative = spans.filter { span in
                !poolCumulativeIndicators.contains { span.text.contains($0) }
            }
            guard nonCumulative.count > 1 else { return (nil, spans.map(\.text)) }

            let allRestatement = nonCumulative.allSatisfy { span in
                poolRestatementPrefixes.contains { span.text.hasPrefix($0) }
            }
            let actionSpans = nonCumulative.filter { span in
                guard !allRestatement,
                      poolRestatementPrefixes.contains(where: { span.text.hasPrefix($0) }),
                      dateTimeCue(in: span.text) == nil,
                      cardTailCue(in: span.text) == nil else {
                    return true
                }
                return false
            }
            guard actionSpans.count > 1 else { return (nil, spans.map(\.text)) }

            let quantityCount = actionSpans.filter { hasTransactionQuantity(in: $0.text) }.count
            let distinctDateCount = Set(actionSpans.compactMap { dateTimeCue(in: $0.text) }).count
            let distinctCardCount = Set(actionSpans.compactMap { cardTailCue(in: $0.text) }).count
            let hasRepeatedVerb = Set(actionSpans.map(\.verbCore)).count < actionSpans.count
            guard quantityCount > 1 || distinctDateCount > 1 || distinctCardCount > 1 || hasRepeatedVerb else {
                return (nil, spans.map(\.text))
            }

            guard let excerpt = uniqueExcerptRange() else { return (nil, spans.map(\.text)) }
            let hits = actionSpans.filter { excerpt.overlaps($0.range) }
            guard hits.count == 1, let hit = hits.first else { return (nil, spans.map(\.text)) }
            return (text.utf8.distance(from: text.startIndex, to: hit.verbRange.lowerBound), [hit.text])

        case .balanceCheckpoint:
            let allSpans = confirmedBalanceClauseSpans(in: text)
            let spans = allSpans.filter { hasBalanceQuantity(in: $0.text) }
            guard spans.count > 1 else { return (nil, allSpans.map(\.text)) }
            guard let excerpt = uniqueExcerptRange() else { return (nil, allSpans.map(\.text)) }
            let hits = spans.filter { excerpt.overlaps($0.range) }
            guard hits.count == 1, let hit = hits.first else { return (nil, allSpans.map(\.text)) }
            return (text.utf8.distance(from: text.startIndex, to: hit.range.lowerBound), [hit.text])

        default:
            return (nil, [])
        }
    }

    private static func poolActionLocation(_ item: FactReadItem, in text: String) -> (offset: Int?, text: String) {
        let scope = poolActionScope(item, in: text)
        return scope.offset != nil ? (scope.offset, scope.clauses[0]) : (nil, text)
    }

    private static func clauseSpans(in text: String) -> [ClauseSpan] {
        text.split(whereSeparator: { "，,。；;！!？?\n\r".contains($0) }).compactMap { slice in
            var clause = slice.drop(while: \.isWhitespace)
            while clause.first == "【", let end = clause.firstIndex(of: "】") {
                clause = clause[clause.index(after: end)...].drop(while: \.isWhitespace)
            }
            guard let last = clause.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            let body = clause[...last]
            return ClauseSpan(text: String(body), range: body.startIndex..<body.endIndex)
        }
    }

    private static func confirmedUsageClauseSpans(in text: String) -> [ConfirmedUsageSpan] {
        var matched: [ConfirmedUsageSpan] = []
        for span in clauseSpans(in: text) {
            let clause = span.text
            guard !clause.isEmpty, !usageClauseStartBlockers.contains(where: { clause.hasPrefix($0) }) else { continue }

            let nsClause = clause as NSString
            let matches = completedUsageRegex.matches(in: clause, range: NSRange(location: 0, length: nsClause.length))
            for match in matches {
                guard let range = Range(match.range, in: clause) else { continue }
                let prefix = String(clause[..<range.lowerBound])
                let suffix = String(clause[range.upperBound...])
                if usagePrefixMultiCharBlockers.contains(where: { prefix.contains($0) })
                    || usageImmediatePrefixBlockers.contains(where: { prefix.hasSuffix($0) })
                    || usageSuffixBlockers.contains(where: { suffix.hasPrefix($0) }) {
                    continue
                }
                let utf16Start = text.utf16.index(span.range.lowerBound, offsetBy: match.range.location)
                let utf16End = text.utf16.index(utf16Start, offsetBy: match.range.length)
                let verbRange = (utf16Start.samePosition(in: text) ?? span.range.lowerBound)..<(utf16End.samePosition(in: text) ?? span.range.upperBound)
                let verbText = String(clause[range])
                if verbText.hasPrefix("另"), !verbText.hasPrefix("另已"),
                   matched.isEmpty || dateTimeCue(in: prefix) == nil || !hasTransactionQuantity(in: suffix) { continue }
                let verbCore = usageVerbCores.first { verbText.contains($0) } ?? verbText
                matched.append(ConfirmedUsageSpan(text: clause, range: span.range, verbRange: verbRange, verbCore: verbCore))
                break
            }
        }
        return matched
    }

    private static func confirmedBalanceClauseSpans(in text: String) -> [ClauseSpan] {
        clauseSpans(in: text).filter { span in
            let clause = span.text
            let lowered = clause.lowercased()
            return !clause.isEmpty
                && !balanceClauseStartBlockers.contains(where: { clause.hasPrefix($0) })
                && !balanceClauseBlockers.contains(where: { lowered.contains($0) })
                && balanceClauseCues.contains(where: { lowered.contains($0) })
        }
    }

    private static func hasTransactionQuantity(in clause: String) -> Bool {
        let stripped = clause.replacing(
            /(?:剩余|还剩|余额|可用|限(?:用|享|次)?|最多|上限|共计?|累计|总计)\s*[0-9一二两三四五六七八九十]+(?:\.[0-9]+)?\s*[次点]/,
            with: ""
        )
        return stripped.firstMatch(of: /[0-9一二两三四五六七八九十]+(?:\.[0-9]+)?\s*[次点]/) != nil
    }

    private static func hasBalanceQuantity(in clause: String) -> Bool {
        let lowered = clause.lowercased()
        return lowered.firstMatch(of: /[0-9一二两三四五六七八九十]+(?:\.[0-9]+)?\s*[次点]/) != nil
            || lowered.firstMatch(of: /(?:剩余|还剩|余额|可用|remaining|balance)\s*[:：]?\s*[0-9]+(?:\.[0-9]+)?/) != nil
    }

    private static func dateTimeCue(in clause: String) -> String? {
        clause.firstMatch(
            of: #/(?:\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?|\d{1,2}月\d{1,2}[日号]?|\d{1,2}/\d{1,2}|(?:周|星期)[一二三四五六日天]|上午|下午|中午|晚上|今日|今天|昨日|昨天|前天)/#
        ).map { String($0.output) }
    }

    private static func cardTailCue(in clause: String) -> String? {
        guard let match = clause.firstMatch(of: /(?:尾号|卡号?\*?)\s*([0-9]{4})/) else { return nil }
        return String(match.1)
    }

    private static func hasConfirmedUsageEvidence(in text: String) -> Bool {
        !confirmedUsageClauseSpans(in: text).isEmpty
    }

    private static func isNonRewardClaimMarketing(blockText: String, summary: String) -> Bool {
        let combined = "\(blockText) \(summary)"
        if (combined.contains("白金卡升级资格") || combined.contains("升级白金卡") || combined.contains("卡升级资格"))
            && (combined.contains("可提额度") || combined.contains("查看额度") || combined.contains("畅享高端权益")) {
            return true
        }
        if combined.contains("成功绑定") && combined.contains("礼品卡") {
            return true
        }
        return false
    }

    private static func normalizeMatchText(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined()
    }
}
