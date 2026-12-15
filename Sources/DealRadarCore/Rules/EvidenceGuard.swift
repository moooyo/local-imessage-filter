import Foundation

// MARK: - EvidenceGuard Outcomes

public enum GuardedFactDecision: Equatable, Sendable {
    case appendCommunityEvidence(OfferEvidence)
    case confirmEnrollment(offerId: String, periodKey: String, originKey: String, sourceId: String)
    case recordProgress(offerId: String, periodKey: String, snapshot: ProgressSnapshot)
    case grantEntitlements(records: [EntitlementRecord])
    case appendEntitlementLog(entitlementIssuer: String, canonicalIssuer: String, entry: EntitlementLogEntry)
    case queueAmbiguousPendingFact(PendingFactItem)
    case rejected(reason: String)
}

public enum GuardedPosterCodeDecision: Equatable, Sendable {
    case accepted(OfferEntry)
    case rejected(reason: String)
}

/// Deterministic validation gate standing between every AI-originated proposal and SQLite persistence.
public enum EvidenceGuard {
    private static let reservationKeywords = ["预约已确认", "预约确认", "预约成功", "邀请评价", "服务评价"]

    /// Validates a single 15-field `FactReadItem` against source authority, explicit-campaign gating,
    /// airline mileage boundaries, category-enforced arithmetic sign, negation safety, future-cutoff clamping,
    /// anchor integrity, and ambiguous multi-candidate routing.
    public static func validateFact(
        _ item: FactReadItem,
        source: SourceRecord,
        matchedOfferIds: [String] = [],
        targetOffer: OfferRecord? = nil,
        existingParticipation: ParticipationRecord? = nil,
        itemIndex: Int = 0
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

        // 5. Reservation vs. usage check: service reservations / rating invites never debit logs_json.
        let blockText = source.blocks.first(where: { $0.id == anchor })?.text ?? source.rawText
        if item.category == .usage,
           reservationKeywords.contains(where: { blockText.contains($0) || item.summary.contains($0) }),
           !blockText.contains("核销"),
           !blockText.contains("扣减"),
           !blockText.contains("已使用") {
            return .rejected(reason: "service_reservation_not_usage")
        }

        let sourceDate = ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone)
        let clampedCutoff = clampFutureCutoff(rawCutoff: item.cutoffDate, receivedDate: sourceDate)
        let resolvedPeriod = resolvePeriodKey(explicitPeriod: item.period, receivedDate: sourceDate)

        // 6. Campaign-bound mutations: enrollment, progress, achievement require explicit `campaignName != nil`.
        switch item.category {
        case .enrollment, .progress, .achievement:
            let cleanCampaign = item.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !cleanCampaign.isEmpty else {
                return .rejected(reason: "missing_explicit_campaign_name")
            }
            if matchedOfferIds.count > 1 {
                let pendingId = "\(source.id):\(anchor):\(item.category.rawValue):\(itemIndex)"
                return .queueAmbiguousPendingFact(
                    PendingFactItem(id: pendingId, fact: item, candidateOfferIds: matchedOfferIds)
                )
            }
            guard let offerId = matchedOfferIds.first ?? targetOffer?.id else {
                return .rejected(reason: "no_matched_campaign_offer")
            }
            if let offer = targetOffer, offer.followOverride == .ignored {
                return .rejected(reason: "permanently_ignored_offer")
            }
            if let existing = existingParticipation, existing.enrollmentState == .stopped {
                return .rejected(reason: "explicitly_stopped_participation")
            }

            let originKey = "\(source.id):\(anchor):\(item.category.rawValue):\(itemIndex)"
            if item.category == .enrollment {
                guard item.polarity == .confirmed else {
                    return .rejected(reason: "enrollment_not_confirmed")
                }
                return .confirmEnrollment(offerId: offerId, periodKey: resolvedPeriod, originKey: originKey, sourceId: source.id)
            }

            let scaledValue: ScaledQuantity?
            if let amount = item.amount, let unit = item.unit {
                scaledValue = ScaledQuantity(double: abs(amount), unit: unit)
            } else {
                scaledValue = nil
            }

            let isGap = item.progressKind == .remainingGap
            let isAchieved = item.category == .achievement || item.progressKind == .achieved
            let snapshot = ProgressSnapshot(
                originKey: originKey,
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
            if item.category == .awardDelivered && item.polarity != .confirmed {
                return .rejected(reason: "award_delivered_requires_confirmed_polarity")
            }
            if matchedOfferIds.count > 1 {
                let pendingId = "\(source.id):\(anchor):\(item.category.rawValue):\(itemIndex)"
                return .queueAmbiguousPendingFact(
                    PendingFactItem(id: pendingId, fact: item, candidateOfferIds: matchedOfferIds)
                )
            }
            let linkedOfferId = matchedOfferIds.first ?? targetOffer?.id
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
            if let amount = item.amount, let unit = item.unit {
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
                for idx in 0..<count {
                    let originKey = "\(source.id):\(anchor):grant:\(itemIndex)_\(idx)"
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
            guard let rawAmount = item.amount, let unit = item.unit else {
                return .rejected(reason: "missing_amount_or_unit")
            }
            // Deterministic sign enforcement in Swift: never trust LLM's arithmetic sign!
            let absMinor = ScaledQuantity(double: abs(rawAmount), unit: unit).minorUnits
            let logKind: EntitlementLogKind
            let signedMinor: Int64
            if item.category == .usage {
                logKind = .use
                signedMinor = -absMinor
            } else {
                logKind = .balanceCheckpoint
                signedMinor = absMinor
            }
            let originKey = "\(source.id):\(anchor):\(item.category.rawValue):\(itemIndex)"
            let entry = EntitlementLogEntry(
                originKey: originKey,
                kind: logKind,
                deltaMinorUnits: signedMinor,
                unit: unit,
                effectiveAt: source.receivedAt,
                origin: .official,
                sourceId: source.id,
                sourceBlock: anchor,
                createdAt: source.receivedAt
            )
            return .appendEntitlementLog(
                entitlementIssuer: item.issuer,
                canonicalIssuer: IssuerRegistry.canonicalName(for: item.issuer),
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
}
