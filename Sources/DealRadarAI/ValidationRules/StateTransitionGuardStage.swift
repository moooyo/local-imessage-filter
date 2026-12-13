import Foundation

/// Stage 6 of `OfferValidationPipeline`: Hard anti-corruption invariants protecting the SQLite
/// deals & campaign progress ledger against malformed LLM state transitions.
///
/// Enforces 4 non-negotiable safety invariants:
/// 1. **Unknown alias guard:** References outside `activeDeals` (`D1..D4`) safely downgrade to `.createNew`
///    (or `.reject` when no offer payload exists).
/// 2. **Cross-issuer guard:** Prevents merging/updating across two different canonical banks/airlines/card networks.
/// 3. **Conflicting verified coupon code guard:** Prevents merging two distinct single-use vouchers into one deal.
/// 4. **Cross-period / conflicting-tier merge guard + low-confidence progress confirmation guard:**
///    Prevents merging offers from different billing months/periods or incompatible spend targets,
///    and marks low-confidence (`< 0.72`) `.progressUpdate` snapshots as `requiresConfirmation = true`.
public enum StateTransitionGuardStage {
    private static let explicitMonthRegex = try! NSRegularExpression(
        pattern: #"(?:(20\d{2})\s*[年\-/.]\s*)?(1[0-2]|0?[1-9])\s*月"#
    )

    public static func apply(
        to envelope: OfferDecisionEnvelope,
        input: DealAnalysisInput,
        facts: GroundedMessageFacts,
        activeDeals: [ActiveDealContextCard]
    ) -> OfferDecisionEnvelope {
        var result = envelope
        let byAlias = Dictionary(uniqueKeysWithValues: activeDeals.map { ($0.alias.uppercased(), $0) })
        let byID = Dictionary(uniqueKeysWithValues: activeDeals.map { ($0.dealID, $0) })

        func resolveTarget(id: UUID, alias: String) -> ActiveDealContextCard? {
            if let card = byAlias[alias.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()],
               card.dealID == id {
                return card
            }
            if let card = byID[id] {
                return card
            }
            return byAlias[alias.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()]
        }

        switch envelope.decision {
        case .reject, .createNew:
            return result

        case .mergeInto(let targetID, let targetAlias, let delta, let fallbackOffer):
            // Invariant 1: Unknown alias -> downgrade safely to .createNew
            guard let target = resolveTarget(id: targetID, alias: targetAlias) else {
                result.downgradedFromAction = .mergeInto
                result.decision = fallbackOffer.isDeal
                    ? .createNew(offer: fallbackOffer)
                    : .reject(intent: "other_noise", reason: "状态路由引用的目标活动不存在")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.unknown_alias",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(targetAlias))",
                    after: result.decision.actionKind.rawValue,
                    note: "Active deal alias not found in retrieved context"
                ))
                return result
            }

            // Invariant 2: Cross-issuer merge guard
            if let conflictReason = detectCrossIssuerConflict(
                incomingIssuer: fallbackOffer.issuerName,
                facts: facts,
                targetIssuer: target.issuerName
            ) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_issuer_mismatch",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias):\(target.issuerName))",
                    after: "create_new(\(fallbackOffer.issuerName))",
                    note: conflictReason
                ))
                return result
            }

            // Invariant 3: Conflicting verified coupon codes / passphrases guard
            let existingCodes = Set(target.verifiedCodes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
            let incomingCodes = Set(
                (delta.newActionEntries + fallbackOffer.actionEntries)
                    .filter { ($0.kind == .couponCode || $0.kind == .passphrase) && $0.verifiedInSource }
                    .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            )
            if !existingCodes.isEmpty && !incomingCodes.isEmpty && existingCodes.isDisjoint(with: incomingCodes) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_coupon_code",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias))",
                    after: "create_new",
                    note: "Incoming verified voucher code(s) conflict with existing deal code(s)"
                ))
                return result
            }

            // Invariant 4: Cross-period or conflicting campaign spend-target guard
            if target.offerKind == .campaign {
                if let periodConflict = detectPeriodConflict(
                    sourceText: facts.combinedSource,
                    receivedAt: input.receivedAt,
                    targetPeriodKey: target.periodKey
                ) {
                    result.downgradedFromAction = .mergeInto
                    result.decision = .createNew(offer: fallbackOffer)
                    result.validationTrace.append(RuleAuditEvent(
                        ruleID: "state_guard.cross_period_conflict",
                        stage: .stateTransitionGuard,
                        action: .overrodeField,
                        field: "decision.action",
                        before: "merge_into(\(target.alias):\(target.periodKey ?? ""))",
                        after: "create_new",
                        note: periodConflict
                    ))
                    return result
                }

                if let targetVal = target.targetValue, targetVal > 0,
                   let incomingCamp = fallbackOffer.campaignDetails,
                   let targetUnit = target.progressUnit,
                   targetUnit == incomingCamp.progressUnit,
                   case let incomingVal = incomingCamp.effectiveTarget, incomingVal > 0 {
                    let ratio = abs(incomingVal - targetVal) / max(targetVal, incomingVal)
                    if ratio > 0.25 {
                        result.downgradedFromAction = .mergeInto
                        result.decision = .createNew(offer: fallbackOffer)
                        result.validationTrace.append(RuleAuditEvent(
                            ruleID: "state_guard.conflicting_campaign_target",
                            stage: .stateTransitionGuard,
                            action: .overrodeField,
                            field: "decision.action",
                            before: "merge_into(\(target.alias):target=\(targetVal))",
                            after: "create_new(target=\(incomingVal))",
                            note: "Campaign target differs by >25% from existing deal"
                        ))
                        return result
                    }
                }

                // Incompatible currency unit (e.g., USD campaign vs CNY instant voucher)
                if target.progressUnit == .usd {
                    let mentionsUSD = facts.combinedSource.range(of: #"(?:美元|美金|USD|\$)"#, options: [.regularExpression, .caseInsensitive]) != nil
                    let mentionsCNY = facts.combinedSource.range(of: #"\d+\s*元"#, options: .regularExpression) != nil
                    if mentionsCNY && !mentionsUSD {
                        result.downgradedFromAction = .mergeInto
                        result.decision = .createNew(offer: fallbackOffer)
                        result.validationTrace.append(RuleAuditEvent(
                            ruleID: "state_guard.currency_unit_mismatch",
                            stage: .stateTransitionGuard,
                            action: .overrodeField,
                            field: "decision.action",
                            before: "merge_into(\(target.alias):usd)",
                            after: "create_new(cny)",
                            note: "Incoming CNY offer cannot merge into existing USD campaign"
                        ))
                        return result
                    }
                }
            }

            return result

        case .progressUpdate(let targetID, let targetAlias, var snapshot):
            // Invariant 1: Unknown alias -> reject safely (cannot mutate unknown ledger)
            guard let target = resolveTarget(id: targetID, alias: targetAlias) else {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "进度更新未匹配到有效的追踪活动")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.unknown_alias",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: targetAlias,
                    after: "reject",
                    note: "Progress update referenced unknown alias"
                ))
                return result
            }

            // Invariant 2: Cross-issuer guard on progress updates
            if let conflictReason = detectCrossIssuerConflict(
                incomingIssuer: "",
                facts: facts,
                targetIssuer: target.issuerName
            ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "进度通知机构与追踪活动不一致（\(conflictReason)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_issuer_mismatch",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: "\(target.alias):\(target.issuerName)",
                    after: "reject",
                    note: conflictReason
                ))
                return result
            }

            // Invariant 4a: Pure enrollment receipt is never a campaign progress update
            if OfferGuardPredicates.isPureEnrollmentReceipt(in: facts.combinedSource)
                && snapshot.currentValue == nil
                && snapshot.signedDelta == nil
                && !snapshot.isCompleted {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "enrollment_receipt", reason: "单纯报名成功回执，不包含实际消费进度数值")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.enrollment_receipt_not_progress",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.action",
                    before: "progress_update(\(target.alias))",
                    after: "reject",
                    note: "Blocked pure enrollment receipt from mutating campaign progress ledger"
                ))
                return result
            }

            // Invariant 4b: Low-confidence or value-less progress update downgrades to pending confirmation
            let hasNumericSignal = snapshot.currentValue != nil || snapshot.signedDelta != nil || snapshot.isCompleted
            if snapshot.confidence < 0.72 || !hasNumericSignal {
                snapshot.requiresConfirmation = true
                result.decision = .progressUpdate(targetDealID: target.dealID, targetAlias: target.alias, snapshot: snapshot)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.low_confidence_progress_downgrade",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "snapshot.requiresConfirmation",
                    before: "false",
                    after: "true",
                    note: "Confidence \(String(format: "%.2f", snapshot.confidence)) < 0.72 or missing numeric signal"
                ))
            }
            return result

        case .completeAndReward(let targetID, let targetAlias, _, let newReward):
            guard let target = resolveTarget(id: targetID, alias: targetAlias) else {
                result.downgradedFromAction = .completeAndReward
                if let reward = newReward, reward.isDeal {
                    result.decision = .createNew(offer: reward)
                } else {
                    result.decision = .reject(intent: "other_noise", reason: "达标通知未匹配到有效的追踪活动且无新奖励")
                }
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.unknown_alias",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(targetAlias))",
                    after: result.decision.actionKind.rawValue,
                    note: "Completion target alias missing from active deals"
                ))
                return result
            }

            if let conflictReason = detectCrossIssuerConflict(
                incomingIssuer: newReward?.issuerName ?? "",
                facts: facts,
                targetIssuer: target.issuerName
            ) {
                result.downgradedFromAction = .completeAndReward
                if let reward = newReward, reward.isDeal {
                    result.decision = .createNew(offer: reward)
                } else {
                    result.decision = .reject(intent: "other_noise", reason: "达标通知机构与原活动不一致")
                }
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_issuer_mismatch",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias):\(target.issuerName))",
                    after: result.decision.actionKind.rawValue,
                    note: conflictReason
                ))
                return result
            }

            return result
        }
    }

    // MARK: - Helpers

    internal static func detectCrossIssuerConflict(
        incomingIssuer: String,
        facts: GroundedMessageFacts,
        targetIssuer: String
    ) -> String? {
        let targetCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: targetIssuer)?.canonicalName ?? targetIssuer
        guard !targetCanonical.isEmpty else { return nil }

        // Check strongly grounded sender/signature/URL issuer first, then model-extracted incomingIssuer.
        let bracketIssuer = facts.issuerHints.bracketSignatures
            .compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0) }
            .first
        let groundedPrimary = facts.issuerHints.senderIssuer ?? bracketIssuer ?? facts.issuerHints.urlHostIssuer
        let incomingCanonical: String? = {
            if let g = groundedPrimary,
               g.domain == .bank || g.domain == .airline || g.domain == .cardNetwork {
                return g.canonicalName
            }
            if !incomingIssuer.isEmpty,
               let k = IssuerRegistry.matchKnownIssuer(rawIssuer: incomingIssuer),
               k.domain == .bank || k.domain == .airline || k.domain == .cardNetwork {
                return k.canonicalName
            }
            return nil
        }()

        guard let incomingCanonical, incomingCanonical != targetCanonical else { return nil }
        // Allow co-brand or explicit cross-mention if target issuer is also explicitly named in the message.
        if facts.sourceWithSender.contains(targetCanonical) {
            return nil
        }
        return "Incoming issuer \(incomingCanonical) != target issuer \(targetCanonical)"
    }

    internal static func detectPeriodConflict(
        sourceText: String,
        receivedAt: Date,
        targetPeriodKey: String?
    ) -> String? {
        guard let periodKey = targetPeriodKey,
              periodKey.count == 7,
              periodKey.contains("-") else {
            return nil
        }
        let parts = periodKey.split(separator: "-")
        guard parts.count == 2,
              let targetYear = Int(parts[0]),
              let targetMonth = Int(parts[1]) else {
            return nil
        }

        let nsRange = NSRange(sourceText.startIndex..<sourceText.endIndex, in: sourceText)
        let matches = explicitMonthRegex.matches(in: sourceText, range: nsRange)
        guard !matches.isEmpty else { return nil }

        let anchorYear = Calendar(identifier: .gregorian).component(.year, from: receivedAt)
        var mentionedMonths: Set<String> = []
        for m in matches {
            let year: Int
            if m.range(at: 1).location != NSNotFound,
               let r1 = Range(m.range(at: 1), in: sourceText),
               let parsedYear = Int(sourceText[r1]) {
                year = parsedYear
            } else {
                year = anchorYear
            }
            if let r2 = Range(m.range(at: 2), in: sourceText),
               let parsedMonth = Int(sourceText[r2]) {
                mentionedMonths.insert(String(format: "%04d-%02d", year, parsedMonth))
            }
        }
        let targetKeyNormalized = String(format: "%04d-%02d", targetYear, targetMonth)
        if !mentionedMonths.isEmpty && !mentionedMonths.contains(targetKeyNormalized) {
            return "Incoming period \(mentionedMonths.sorted().joined(separator: ",")) != target period \(targetKeyNormalized)"
        }
        return nil
    }
}
