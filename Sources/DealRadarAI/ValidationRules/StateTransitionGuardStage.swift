import Foundation

/// Stage 6 of `OfferValidationPipeline`: Hard anti-corruption invariants protecting the SQLite
/// deals & campaign progress ledger against malformed LLM state transitions.
///
/// Enforces 4 non-negotiable safety invariants:
/// 1. **Unknown alias guard:** References outside `activeDeals` (`D1..D4`) safely downgrade to `.createNew`
///    (or `.reject` when no offer payload exists).
/// 2. **Cross-issuer guard:** Prevents merging/updating across two different canonical banks/airlines/card networks.
/// 3. **Conflicting verified coupon code guard:** Prevents merging two distinct single-use vouchers into one deal.
/// 4. **Condition AST compatibility guard + progress confirmation guard:**
///    Compiles target and incoming offers into `OfferRuleSpec` ASTs via `OfferConditionCompiler` and blocks
///    region, card-kind, period, campaign-target, currency-unit, and reward-voucher-tier conflicts across
///    `.mergeInto`, `.progressUpdate`, and `.completeAndReward`, while rejecting pure enrollment receipts
///    and marking low-confidence (`< 0.72`) `.progressUpdate` snapshots as `requiresConfirmation = true`.
public enum StateTransitionGuardStage {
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
            let norm = alias.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if let card = byAlias[norm], card.dealID == id {
                return card
            }
            if let card = byID[id] {
                return card
            }
            return byAlias[norm]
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

            // Invariant 4: Structured Condition AST compatibility guard
            if let conflict = detectRuleConflict(
                target: target,
                incomingOffer: fallbackOffer,
                sourceText: facts.combinedSource,
                receivedAt: input.receivedAt
            ) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: conflict.auditRuleID,
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias))",
                    after: "create_new",
                    note: conflict.reason
                ))
                return result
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

            // Invariant 2b: Structured Condition AST compatibility guard
            if let conflict = detectRuleConflict(
                target: target,
                incomingOffer: nil,
                sourceText: facts.combinedSource,
                receivedAt: input.receivedAt,
                incomingHasLiveProgressCue: containsLiveProgressBroadcastCue(in: facts.combinedSource)
            ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "活动条件不一致，已阻止误更新（\(conflict.reason)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: conflict.auditRuleID,
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: target.alias,
                    after: "reject",
                    note: conflict.reason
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

            if let conflict = detectRuleConflict(
                target: target,
                incomingOffer: newReward,
                sourceText: facts.combinedSource,
                receivedAt: input.receivedAt,
                incomingHasLiveProgressCue: containsLiveProgressBroadcastCue(in: facts.combinedSource)
                    || facts.hasExplicitCompletionNoticeCue
            ) {
                result.downgradedFromAction = .completeAndReward
                if let reward = newReward, reward.isDeal {
                    result.decision = .createNew(offer: reward)
                } else {
                    result.decision = .reject(intent: "other_noise", reason: conflict.reason)
                }
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: conflict.auditRuleID,
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias))",
                    after: result.decision.actionKind.rawValue,
                    note: conflict.reason
                ))
                return result
            }

            return result
        }
    }

    // MARK: - Helpers

    internal static func containsLiveProgressBroadcastCue(in text: String) -> Bool {
        text.range(
            of: #"(?:已累计|当前进度|进度播报|进度提醒|进度更新|已完成\s*\d+|还差\s*\d+|再(?:消费|刷|飞|乘机)\s*\d+|距(?:离)?[^\n]{0,14}达标[^\n]{0,8}还差)"#,
            options: .regularExpression
        ) != nil
    }

    internal static func detectRuleConflict(
        target: ActiveDealContextCard,
        incomingOffer: DealAnalysisResult?,
        sourceText: String,
        receivedAt: Date,
        incomingHasLiveProgressCue: Bool = false
    ) -> RuleIncompatibility? {
        let targetSpec = OfferConditionCompiler.compile(from: target, receivedAt: receivedAt)
        let incomingSpec = OfferConditionCompiler.compile(
            offerKind: incomingOffer?.offerKind ?? target.offerKind,
            issuerName: incomingOffer?.issuerName ?? target.issuerName,
            title: incomingOffer?.title ?? "",
            benefitSummary: incomingOffer?.benefitSummary ?? "",
            regionScope: incomingOffer?.regionScope ?? "",
            conditions: incomingOffer?.conditions ?? [],
            periodKey: nil,
            expireDateISO: nil,
            fallbackTargetValue: incomingOffer?.campaignDetails?.effectiveTarget,
            fallbackProgressUnit: incomingOffer?.campaignDetails?.progressUnit,
            sourceText: sourceText,
            receivedAt: receivedAt
        )
        return targetSpec.firstConflict(
            with: incomingSpec,
            incomingHasLiveProgressCue: incomingHasLiveProgressCue
        )
    }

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
}
