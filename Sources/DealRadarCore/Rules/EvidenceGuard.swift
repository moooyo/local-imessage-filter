import CryptoKit
import Foundation

// MARK: - EvidenceGuard Outcomes

public enum GuardedFactDecision: Equatable, Sendable {
    case appendCommunityEvidence(OfferEvidence)
    case confirmEnrollment(offerId: String, periodKey: String, originKey: String, sourceId: String)
    case recordProgress(offerId: String, periodKey: String, snapshot: ProgressSnapshot)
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
        let cardCandidates: [EntitlementRecord]?
        if let rawLast4 = item.cardLast4 {
            let digits = rawLast4.filter(\.isNumber)
            if digits.count == 4 {
                let matchingHoldingIds = Set(
                    holdings
                        .filter {
                            $0.active
                                && IssuerRegistry.canonicalName(for: $0.institution) == canonicalIssuer
                                && $0.last4?.filter(\.isNumber) == digits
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
        let campaignMatches: [EntitlementRecord]
        if let rawCampaign = item.campaignName {
            let normCampaign = normalizeMatchText(rawCampaign)
            if normCampaign.count >= 2 {
                campaignMatches = compatible.filter { pool in
                    let titleNorm = normalizeMatchText(pool.title)
                    return titleNorm.count >= 2 && (titleNorm.contains(normCampaign) || normCampaign.contains(titleNorm))
                }
            } else {
                campaignMatches = []
            }
        } else {
            campaignMatches = []
        }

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
            if card.isEmpty {
                return []
            }
            return Array(Set(card + service)).sorted { $0.id < $1.id }
        }
    }

    /// Validates a single 15-field `FactReadItem` against source authority, explicit-campaign gating,
    /// airline mileage boundaries, category-enforced arithmetic sign, negation/future-expectation safety,
    /// future-cutoff clamping, anchor integrity, and ambiguous multi-candidate (offer or pool) routing.
    public static func validateFact(
        _ item: FactReadItem,
        source: SourceRecord,
        matchedOfferIds: [String] = [],
        targetOffer: OfferRecord? = nil,
        existingParticipation: ParticipationRecord? = nil,
        candidateEntitlements: [EntitlementRecord]? = nil,
        holdings: [HoldingRecord] = []
    ) -> GuardedFactDecision {
        // 1. Anchor integrity check: src must match a host-assigned block or QR anchor on `source`.
        let validBlockIds = Set(source.blocks.map(\.id))
        let validQRIds = Set(source.visionCodes.map(\.id))
        let anchor = item.src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !anchor.isEmpty, (validBlockIds.contains(anchor) || validQRIds.contains(anchor)) else {
            return .rejected(reason: "invalid_anchor:\(anchor)")
        }

        // 2. Source authority: wx_group may ONLY emit attributed community reports, never personal confirmed mutations.
        if source.kind == .wxGroup {
            if item.category == .communityReport || item.polarity == .attributedOther {
                let speaker = source.blocks.first(where: { $0.id == anchor })?.author ?? source.senderId
                let evidence = OfferEvidence(
                    sourceId: source.id,
                    blockId: anchor,
                    kind: .community,
                    speaker: speaker,
                    note: item.summary,
                    observedAt: source.receivedAt
                )
                return .appendCommunityEvidence(evidence)
            }
            return .rejected(reason: "wx_group_personal_mutation_blocked")
        }

        // Community report from non-group sources (if ever emitted)
        if item.category == .communityReport || item.polarity == .attributedOther {
            let speaker = source.blocks.first(where: { $0.id == anchor })?.author
            return .appendCommunityEvidence(
                OfferEvidence(
                    sourceId: source.id,
                    blockId: anchor,
                    kind: .community,
                    speaker: speaker,
                    note: item.summary,
                    observedAt: source.receivedAt
                )
            )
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
        let blockText = source.blocks.first(where: { $0.id == anchor })?.text ?? source.rawText
        if item.category == .usage,
           (reservationOrNonUsageIndicators.contains(where: { blockText.contains($0) })
                || reservationSummaryIndicators.contains(where: { item.summary.contains($0) })),
           !hasConfirmedUsageEvidence(in: blockText) {
            return .rejected(reason: "service_reservation_not_usage")
        }

        let sourceDate = ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone)
        let clampedCutoff = clampFutureCutoff(rawCutoff: item.cutoffDate, receivedDate: sourceDate)
        let resolvedPeriod = resolvePeriodKey(explicitPeriod: item.period, receivedDate: sourceDate)
        let stableKey = stableFactKey(sourceId: source.id, anchor: anchor, item: item)
        let sortedOfferIds = Array(Set(matchedOfferIds)).sorted()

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
            if let offer = targetOffer, offer.followOverride == .ignored {
                return .rejected(reason: "permanently_ignored_offer")
            }
            if let existing = existingParticipation, existing.enrollmentState == .stopped {
                return .rejected(reason: "explicitly_stopped_participation")
            }

            if item.category == .enrollment {
                return .confirmEnrollment(offerId: offerId, periodKey: resolvedPeriod, originKey: stableKey, sourceId: source.id)
            }

            let scaledValue: ScaledQuantity?
            if let amount = item.amount, amount.isFinite, let unit = item.unit {
                scaledValue = ScaledQuantity(double: abs(amount), unit: unit)
            } else {
                scaledValue = nil
            }

            let isGap = item.progressKind == .remainingGap
            let isAchieved = item.polarity == .confirmed && (item.category == .achievement || item.progressKind == .achieved)
            let snapshot = ProgressSnapshot(
                originKey: stableKey,
                label: item.summary,
                value: scaledValue,
                isRemainingGap: isGap,
                isAchieved: isAchieved,
                cutoffDate: clampedCutoff,
                isManualOverride: false,
                origin: .official,
                sourceId: source.id,
                sourceBlock: anchor,
                createdAt: source.receivedAt
            )
            return .recordProgress(offerId: offerId, periodKey: resolvedPeriod, snapshot: snapshot)

        case .awardPromised, .claimUnlocked, .awardDelivered:
            // Payout stage separation: promised -> .promised, claim_unlocked -> .claimable, delivered -> .available
            if (item.category == .awardDelivered || item.category == .claimUnlocked) && item.polarity != .confirmed {
                return .rejected(reason: "\(item.category.rawValue)_requires_confirmed_polarity")
            }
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
            let targetState: EntitlementState
            let family: WalletFamily
            switch item.category {
            case .awardPromised:
                targetState = .promised
                family = .voucherInstance
            case .claimUnlocked:
                targetState = .claimable
                family = .recurringClaimRight
            case .awardDelivered:
                targetState = .available
                family = .voucherInstance
            default:
                targetState = .available
                family = .voucherInstance
            }

            let batchId = "\(source.id):\(anchor)"
            let count = max(1, item.quantity ?? 1)
            let valueDisplay: String
            if let amount = item.amount, amount.isFinite, let unit = item.unit {
                valueDisplay = ScaledQuantity(double: abs(amount), unit: unit).formattedString
            } else {
                valueDisplay = item.summary
            }

            var records: [EntitlementRecord] = []
            if let code = item.credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
                let originKey = "\(source.id):\(anchor):grant:\(code)"
                records.append(
                    EntitlementRecord(
                        originKey: originKey,
                        family: family,
                        issuer: item.issuer,
                        title: item.campaignName ?? item.summary,
                        valueDisplay: valueDisplay,
                        credentialCode: code,
                        linkedOfferId: linkedOfferId,
                        periodKey: item.period,
                        issuanceBatchId: batchId,
                        expiresAt: item.expiresAt,
                        state: targetState,
                        sourceIds: [source.id],
                        createdAt: source.receivedAt,
                        systemUpdatedAt: source.receivedAt
                    )
                )
            } else {
                let fingerprint = factFingerprint(item)
                for slot in 0..<count {
                    let originKey = "\(source.id):\(anchor):grant:\(fingerprint):\(slot)"
                    records.append(
                        EntitlementRecord(
                            originKey: originKey,
                            family: family,
                            issuer: item.issuer,
                            title: item.campaignName ?? item.summary,
                            valueDisplay: valueDisplay,
                            credentialCode: nil,
                            linkedOfferId: linkedOfferId,
                            periodKey: item.period,
                            issuanceBatchId: batchId,
                            expiresAt: item.expiresAt,
                            state: targetState,
                            sourceIds: [source.id],
                            createdAt: source.receivedAt,
                            systemUpdatedAt: source.receivedAt
                        )
                    )
                }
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
                let matchedPools = resolveAllowancePoolCandidates(
                    for: item,
                    source: source,
                    anchor: anchor,
                    candidateEntitlements: candidateEntitlements,
                    holdings: holdings
                )
                if matchedPools.isEmpty {
                    return .rejected(reason: "no_matching_allowance_pool")
                }
                if matchedPools.count == 1 {
                    return .appendTargetedEntitlementLog(entitlementId: matchedPools[0].id, entry: entry)
                }
                return .queueAmbiguousPendingFact(
                    PendingFactItem(
                        id: stableKey,
                        fact: item,
                        candidateOfferIds: [],
                        candidateEntitlementIds: matchedPools.map(\.id),
                        createdAt: source.receivedAt
                    )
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

    private static func resolvePeriodKey(explicitPeriod: String?, receivedDate: CivilDate?) -> String {
        if let explicitPeriod, !explicitPeriod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicitPeriod.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let d = receivedDate {
            return String(format: "%04d-%02d", d.year, d.month)
        }
        return "one_time"
    }

    private static func factFingerprint(_ item: FactReadItem) -> String {
        let issuerKey = IssuerRegistry.canonicalKey(for: item.issuer)
        let amountKey: String
        if let amount = item.amount, amount.isFinite, let unit = item.unit {
            amountKey = "\(ScaledQuantity(double: abs(amount), unit: unit).minorUnits):\(unit.rawValue)"
        } else {
            amountKey = ""
        }
        let parts: [String] = [
            issuerKey,
            item.category.rawValue,
            item.polarity.rawValue,
            normalizeMatchText(item.campaignName ?? ""),
            item.period?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            amountKey,
            item.progressKind?.rawValue ?? "",
            item.cutoffDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            item.credentialCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            item.expiresAt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            item.cardLast4?.filter(\.isNumber) ?? "",
            item.quantity.map(String.init) ?? "",
            // Free-form summary wording may vary across model retries of the same receipt.
            [.usage, .balanceCheckpoint].contains(item.category) ? "" : normalizeMatchText(item.summary),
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
