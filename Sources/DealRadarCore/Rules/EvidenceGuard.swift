import CryptoKit
import Foundation

// MARK: - EvidenceGuard Outcomes

public enum GuardedFactDecision: Equatable, Sendable {
    case appendCommunityEvidence(OfferEvidence)
    case confirmEnrollment(offerId: String, periodKey: String?, originKey: String, sourceId: String)
    case recordProgress(offerId: String, periodKey: String?, snapshot: ProgressSnapshot)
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

    private static let completedUsageRegex = try! NSRegularExpression(
        pattern: "(?:(?:已(?:经)?(?:成功|完成|自动|为您|帮您)?(?:成功|完成)?|已完成|本次(?:已)?)(?:核销|扣减|扣除|使用|消耗)|已(?:从|在|于)[^，,。；;！!？?\\n]{1,16}(?:扣减|扣除|核销|使用)|(?:核销|扣减|扣除|使用)(?:成功|完成))"
    )

    /// Builds a deterministic, array-index-independent origin/pending key for a fact emitted from `(sourceId, anchor)`.
    public static func stableFactKey(sourceId: String, anchor: String, item: FactReadItem) -> String {
        let cleanAnchor = anchor.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(sourceId):\(cleanAnchor):\(item.category.rawValue):\(factFingerprint(item))"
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

        var candidates = candidateEntitlements
            .filter { ent in
                ent.deletedAt == nil
                    && ent.family == .allowancePool
                    && ent.state == .available
                    && IssuerRegistry.canonicalName(for: ent.issuer) == canonicalIssuer
            }
            .sorted { $0.id < $1.id }

        // Never pick an incompatible unit, even if the bank has only one pool.
        if let unit = item.unit {
            candidates = candidates.filter { pool in
                pool.logs.allSatisfy { $0.deletedAt != nil || $0.unit == unit }
            }
        }
        let compatible = candidates
        guard !compatible.isEmpty else { return [] }

        // 1. Evaluate cardLast4 evidence independently: customer-wide unlinked pools remain eligible,
        //    while pools linked exclusively to other cards (including unrecognized cardLast4) are excluded.
        //    Distinguish the benefit provider (e.g. card network or third-party issuer) from the card-issuing bank
        //    by honoring recorded pool-to-holding links and card network alignment.
        let cardCandidates: [EntitlementRecord]?
        if let rawLast4 = item.cardLast4 {
            let digits = rawLast4.filter(\.isNumber)
            if digits.count == 4 {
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
                    pool.linkedHoldingIds.isEmpty || !matchingHoldingIds.isDisjoint(with: pool.linkedHoldingIds)
                }
            } else {
                cardCandidates = nil
            }
        } else {
            cardCandidates = nil
        }

        // 2. Evaluate explicit title / campaignName evidence independently across all compatible pools.
        let blockText = source.blocks.first(where: { $0.id == anchor })?.text ?? source.rawText
        let haystack = normalizeMatchText("\(item.campaignName ?? "") \(item.summary) \(blockText)")

        let fullTitleMatches = compatible.filter { pool in
            let titleNorm = normalizeMatchText(pool.title)
            return titleNorm.count >= 2 && haystack.contains(titleNorm)
        }
        let explicitCampaign = item.campaignName.map(normalizeMatchText) ?? ""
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

        // 3. Reconcile card and service evidence without letting one silently drop conflicting evidence.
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
                id: entry.originKey ?? stableFactKey(sourceId: source.id, anchor: anchor, item: item),
                fact: item,
                candidateEntitlementIds: matched.map(\.id),
                createdAt: source.receivedAt
            )
        )
    }

    /// Validates a single 17-field `FactReadItem` against source authority, explicit-campaign gating,
    /// airline mileage boundaries, category-enforced arithmetic sign, negation/future-expectation safety,
    /// future-cutoff clamping, anchor integrity, and ambiguous multi-candidate (offer or pool) routing.
    public static func validateFact(
        _ item: FactReadItem,
        source: SourceRecord,
        matchedOfferIds: [String] = [],
        targetOffer: OfferRecord? = nil,
        candidateEntitlements: [EntitlementRecord]? = nil,
        holdings: [HoldingRecord] = []
    ) -> GuardedFactDecision {
        // 1. Anchor integrity check: src must match a host-assigned block or QR anchor on `source`.
        let anchor = item.src.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedBlock = source.evidenceBlocks.first(where: { $0.id == anchor })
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

        // 3. Negation & failure safety: negatedOrFailed can never confirm enrollment, achieve goals, or grant/debit.
        if item.polarity == .negatedOrFailed {
            return .rejected(reason: "negated_or_failed_no_positive_mutation")
        }

        // 4. Airline mileage SMS boundary: flight mileage credit/redemption/balance SMS never mutate airline accounts.
        if (item.unit == .miles || IssuerRegistry.isAirline(issuer: item.issuer)),
           [.usage, .balanceCheckpoint, .awardDelivered].contains(item.category),
           item.unit == .miles || item.summary.contains("里程") {
            return .rejected(reason: "airline_mileage_sms_excluded")
        }

        // 5. Reservation vs. usage check: reservations, redemption codes, future instructions,
        //    negated usage clauses, and rating invites never debit logs_json unless completed usage is proven in source text.
        let blockText = matchedBlock?.text ?? source.rawText
        if item.category == .usage,
           (reservationOrNonUsageIndicators.contains(where: { blockText.contains($0) })
                || reservationSummaryIndicators.contains(where: { item.summary.contains($0) })),
           !hasConfirmedUsageEvidence(in: blockText) {
            return .rejected(reason: "service_reservation_not_usage")
        }

        let stableKey = stableFactKey(sourceId: source.id, anchor: anchor, item: item)

        // 6. Campaign-bound mutations: enrollment, progress, achievement require explicit `campaignName != nil` and confirmed polarity.
        switch item.category {
        case .enrollment, .progress, .achievement:
            let cleanCampaign = item.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !cleanCampaign.isEmpty else {
                return .rejected(reason: "missing_explicit_campaign_name")
            }
            guard item.polarity == .confirmed else {
                return .rejected(reason: "\(item.category.rawValue)_not_confirmed")
            }
            let sortedOfferIds = Array(Set(matchedOfferIds)).sorted()
            if sortedOfferIds.count > 1 {
                return .queueAmbiguousPendingFact(
                    PendingFactItem(
                        id: stableKey,
                        fact: item,
                        candidateOfferIds: sortedOfferIds,
                        createdAt: source.receivedAt
                    )
                )
            }
            guard let offerId = sortedOfferIds.first ?? targetOffer?.id else {
                return .rejected(reason: "no_matched_campaign_offer")
            }

            let sourceDate = ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone)
            let clampedCutoff = clampFutureCutoff(rawCutoff: item.cutoffDate, receivedDate: sourceDate)
            // Delivery time is not the business period. Only CampaignScope can infer it from stored rows.
            let resolvedPeriod = item.period.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }

            if item.category == .enrollment {
                return .confirmEnrollment(offerId: offerId, periodKey: resolvedPeriod, originKey: stableKey, sourceId: source.id)
            }

            let scaledValue: ScaledQuantity?
            if let amount = item.amount, amount.isFinite, let unit = item.unit {
                scaledValue = ScaledQuantity(double: abs(amount), unit: unit)
            } else {
                scaledValue = nil
            }

            let resolvedProgressKind = resolveProgressKind(for: item, blockText: blockText)
            let isGap = resolvedProgressKind == .remainingGap
            let isAchieved = item.polarity == .confirmed && (item.category == .achievement || resolvedProgressKind == .achieved)
            let snapshot = ProgressSnapshot(
                originKey: stableKey,
                label: item.summary,
                value: scaledValue,
                progressKind: resolvedProgressKind,
                isRemainingGap: isGap,
                isAchieved: isAchieved,
                cutoffDate: clampedCutoff,
                origin: .official,
                sourceId: source.id,
                sourceBlock: anchor,
                createdAt: source.receivedAt
            )
            return .recordProgress(offerId: offerId, periodKey: resolvedPeriod, snapshot: snapshot)

        case .awardPromised, .claimUnlocked, .awardDelivered:
            // Payout stage separation:
            // promised -> .promised (with explicit official payout deadline only),
            // claim_unlocked -> .claimable,
            // delivered -> .credited for settled cash credits, .available for redeemable vouchers.
            if (item.category == .awardDelivered || item.category == .claimUnlocked) && item.polarity != .confirmed {
                return .rejected(reason: "\(item.category.rawValue)_requires_confirmed_polarity")
            }
            let sortedOfferIds = Array(Set(matchedOfferIds)).sorted()
            if sortedOfferIds.count > 1 {
                return .queueAmbiguousPendingFact(
                    PendingFactItem(
                        id: stableKey,
                        fact: item,
                        candidateOfferIds: sortedOfferIds,
                        createdAt: source.receivedAt
                    )
                )
            }
            let linkedOfferId = sortedOfferIds.first ?? targetOffer?.id

            let trimmedCode = item.credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = trimmedCode.flatMap { $0.isEmpty ? nil : $0 }
            if item.rewardKind == .cashCredit && code != nil {
                return .rejected(reason: "ambiguous_cash_credit_with_credential_code")
            }

            let resolvedRewardKind = resolveRewardKind(for: item, code: code, blockText: blockText)
            let isCashCredit = resolvedRewardKind == .cashCredit

            let targetState: EntitlementState
            let family: WalletFamily
            let resolvedExpiresAt: String?
            let resolvedPayoutDeadline: String?
            let estimatedPayoutDate: String?

            switch item.category {
            case .awardPromised:
                targetState = .promised
                family = isCashCredit ? .recurringClaimRight : .voucherInstance
                resolvedExpiresAt = nil
                let payoutDates = resolvePromisedPayoutDates(for: item, blockText: blockText)
                resolvedPayoutDeadline = payoutDates.officialDeadline
                estimatedPayoutDate = payoutDates.estimatedDate
            case .claimUnlocked:
                targetState = .claimable
                family = .recurringClaimRight
                resolvedExpiresAt = normalizedDateString(item.expiresAt)
                resolvedPayoutDeadline = nil
                estimatedPayoutDate = nil
            default:
                if isCashCredit {
                    targetState = .credited
                    family = .recurringClaimRight
                    resolvedExpiresAt = nil
                } else {
                    targetState = .available
                    family = .voucherInstance
                    resolvedExpiresAt = normalizedDateString(item.expiresAt)
                }
                resolvedPayoutDeadline = nil
                estimatedPayoutDate = nil
            }

            let batchId = "\(source.id):\(anchor)"
            let count = isCashCredit ? 1 : max(1, item.quantity ?? 1)
            let scaledAmount: ScaledQuantity? = if let amount = item.amount, amount.isFinite, let unit = item.unit {
                ScaledQuantity(double: abs(amount), unit: unit)
            } else {
                nil
            }
            let valueDisplay = scaledAmount?.formattedString ?? item.summary

            let cleanCampaign = item.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (cleanCampaign?.isEmpty == false ? cleanCampaign! : item.summary)
            let cleanPeriod = item.period?.trimmingCharacters(in: .whitespacesAndNewlines)
            let periodKey = cleanPeriod.flatMap { $0.isEmpty ? nil : $0 }

            let stageTag = item.category.rawValue
            let originKeys: [String]
            if let code, item.category == .awardDelivered, !isCashCredit {
                originKeys = ["\(source.id):\(anchor):grant:\(stageTag):\(code)"]
            } else {
                let fingerprint = factFingerprint(
                    item,
                    resolvedRewardKind: resolvedRewardKind,
                    resolvedPayoutDeadline: resolvedPayoutDeadline
                )
                originKeys = (0..<count).map { "\(source.id):\(anchor):grant:\(stageTag):\(fingerprint):\($0)" }
            }

            let rewardMetadata = RewardMetadata(
                rewardKind: resolvedRewardKind,
                amountMinorUnits: scaledAmount?.minorUnits,
                amountUnit: scaledAmount?.unit,
                estimatedPayoutDate: estimatedPayoutDate
            )
            let effectiveCode = (item.category == .awardDelivered && !isCashCredit) ? code : nil

            let records = originKeys.map { originKey in
                EntitlementRecord(
                    originKey: originKey,
                    family: family,
                    issuer: item.issuer,
                    title: title,
                    valueDisplay: valueDisplay,
                    credentialCode: effectiveCode,
                    linkedOfferId: linkedOfferId,
                    periodKey: periodKey,
                    issuanceBatchId: batchId,
                    expiresAt: resolvedExpiresAt,
                    expectedPayoutDeadline: resolvedPayoutDeadline,
                    rewardMetadata: rewardMetadata.isEmpty ? nil : rewardMetadata,
                    state: targetState,
                    sourceIds: [source.id],
                    createdAt: source.receivedAt,
                    systemUpdatedAt: source.receivedAt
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
        let text = "\(blockText) \(item.summary)"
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
        let combined = "\(blockText) \(item.summary)".lowercased()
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

        let combined = "\(blockText)\n\(item.summary)"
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

    private static func factFingerprint(
        _ item: FactReadItem,
        resolvedRewardKind: RewardKind? = nil,
        resolvedPayoutDeadline: String? = nil
    ) -> String {
        let issuerKey = IssuerRegistry.canonicalKey(for: item.issuer)
        let amountKey: String
        if let amount = item.amount, amount.isFinite, let unit = item.unit {
            amountKey = "\(ScaledQuantity(double: abs(amount), unit: unit).minorUnits):\(unit.rawValue)"
        } else {
            amountKey = ""
        }
        let polarityKey = item.category == .awardPromised ? "promised" : item.polarity.rawValue
        let normalizedQty = (item.quantity ?? 1) <= 1 ? "" : String(item.quantity!)
        let expiresKey = item.category == .awardPromised ? "" : (normalizedDateString(item.expiresAt) ?? item.expiresAt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let rawPayout = resolvedPayoutDeadline ?? item.payoutDeadline ?? (item.category == .awardPromised ? item.expiresAt : nil)
        let payoutKey = normalizedDateString(rawPayout) ?? rawPayout?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rewardKindKey = (resolvedRewardKind ?? item.rewardKind)?.rawValue ?? ""

        // Deliberately exclude free-form `summary` so rewording the same source anchor stays idempotent.
        let parts: [String] = [
            issuerKey,
            item.category.rawValue,
            polarityKey,
            normalizeMatchText(item.campaignName ?? ""),
            item.period?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            amountKey,
            item.progressKind?.rawValue ?? "",
            item.cutoffDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            item.credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            expiresKey,
            payoutKey,
            rewardKindKey,
            item.cardLast4?.filter(\.isNumber) ?? "",
            normalizedQty,
        ]
        let payload = CoreJSON.encode(parts)
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func hasConfirmedUsageEvidence(in text: String) -> Bool {
        let clauseSeparators = CharacterSet(charactersIn: "，,。；;！!？?\n\r")
        let clauses = text.components(separatedBy: clauseSeparators)
        let clauseStartBlockers = ["如", "若", "当", "凡", "请", "凭", "待", "未", "不", "将", "可", "需", "须"]
        let prefixMultiCharBlockers = [
            "如果", "假如", "倘若", "一旦", "尚未", "暂未",
            "不会", "不可", "不能", "不予", "无需", "未曾",
            "将会", "将要", "即将", "需要", "可以",
            "请凭", "请于", "请到", "请出示", "请扫码",
            "到店", "出示", "扫码", "前往", "逾期", "免扣",
        ]
        let immediatePrefixBlockers = ["未", "不", "非", "免", "如", "若", "将", "待", "可", "需", "须", "请", "凭"]
        let suffixBlockers = [
            "码", "券码", "凭证", "二维码", "规则", "说明", "方式", "流程", "指南", "提醒", "失败",
            "后", "前", "时", "之际", "之时", "之后", "之前", "以后", "以前",
            "不可", "不能", "无法", "不予", "不支持", "不退", "不享", "则", "即", "将", "可", "请",
        ]

        for rawClause in clauses {
            var clause = rawClause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clause.isEmpty else { continue }
            while clause.hasPrefix("【"), let closeIdx = clause.firstIndex(of: "】") {
                clause = String(clause[clause.index(after: closeIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !clause.isEmpty else { continue }
            if clauseStartBlockers.contains(where: { clause.hasPrefix($0) }) {
                continue
            }

            let nsClause = clause as NSString
            let matches = completedUsageRegex.matches(in: clause, range: NSRange(location: 0, length: nsClause.length))
            for match in matches {
                guard let range = Range(match.range, in: clause) else { continue }
                let prefix = String(clause[..<range.lowerBound])
                let suffix = String(clause[range.upperBound...])

                if prefixMultiCharBlockers.contains(where: { prefix.contains($0) }) {
                    continue
                }
                if immediatePrefixBlockers.contains(where: { prefix.hasSuffix($0) }) {
                    continue
                }
                if suffixBlockers.contains(where: { suffix.hasPrefix($0) }) {
                    continue
                }
                return true
            }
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
