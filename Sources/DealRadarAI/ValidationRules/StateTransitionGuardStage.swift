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

            // Invariant 4a: Cross-region merge guard (e.g. 上海地区 vs 北京地区 must stay separate deals)
            let incomingRegion = fallbackOffer.regionScope.isEmpty
                ? RegionExtractor.extract(
                    issuerName: fallbackOffer.issuerName,
                    title: fallbackOffer.title,
                    benefitSummary: fallbackOffer.benefitSummary,
                    conditions: fallbackOffer.conditions,
                    rawText: input.text,
                    ocrText: facts.ocrWithQR
                )
                : fallbackOffer.regionScope
            let targetRegion = target.regionScope.isEmpty
                ? RegionExtractor.extract(
                    issuerName: target.issuerName,
                    title: target.title,
                    benefitSummary: target.benefitSummary,
                    conditions: [],
                    rawText: "",
                    ocrText: ""
                )
                : target.regionScope
            if targetRegion != RegionExtractor.nationalScope
                && incomingRegion != RegionExtractor.nationalScope
                && !RegionExtractor.regionsOverlap(targetRegion, incomingRegion) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_region_conflict",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias):\(targetRegion))",
                    after: "create_new(\(incomingRegion))",
                    note: "Incoming region \(incomingRegion) conflicts with target region \(targetRegion)"
                ))
                return result
            }

            // Invariant 4a2: Debit vs Credit card-kind conflict guard
            if let cardKindConflict = detectCardKindConflict(
                targetText: "\(target.title) \(target.benefitSummary)",
                incomingText: "\(fallbackOffer.title) \(fallbackOffer.benefitSummary) \(facts.combinedSource)"
            ) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.card_kind_conflict",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias))",
                    after: "create_new",
                    note: cardKindConflict
                ))
                return result
            }

            // Invariant 4b: Cross-period or conflicting campaign spend-target guard
            if target.offerKind == .campaign {
                if let periodConflict = detectPeriodConflict(
                    sourceText: facts.combinedSource,
                    receivedAt: input.receivedAt,
                    targetPeriodKey: target.periodKey,
                    targetHintText: "\(target.title) \(target.benefitSummary)",
                    targetExpireDateISO: target.expireDateISO
                ) {
                    result.downgradedFromAction = .mergeInto
                    result.decision = .createNew(offer: fallbackOffer)
                    result.validationTrace.append(RuleAuditEvent(
                        ruleID: "state_guard.cross_period_conflict",
                        stage: .stateTransitionGuard,
                        action: .overrodeField,
                        field: "decision.action",
                        before: "merge_into(\(target.alias):\(target.periodKey ?? target.expireDateISO ?? ""))",
                        after: "create_new",
                        note: periodConflict
                    ))
                    return result
                }

                if let tierConflict = detectTargetTierConflict(
                    target: target,
                    incomingOffer: fallbackOffer,
                    sourceText: facts.combinedSource
                ) {
                    result.downgradedFromAction = .mergeInto
                    result.decision = .createNew(offer: fallbackOffer)
                    result.validationTrace.append(RuleAuditEvent(
                        ruleID: "state_guard.conflicting_campaign_target",
                        stage: .stateTransitionGuard,
                        action: .overrodeField,
                        field: "decision.action",
                        before: "merge_into(\(target.alias))",
                        after: "create_new",
                        note: tierConflict
                    ))
                    return result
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
            } else if target.offerKind == .reward,
                      let voucherConflict = detectRewardVoucherTierConflict(
                          targetText: "\(target.title) \(target.benefitSummary)",
                          incomingText: "\(fallbackOffer.title) \(fallbackOffer.benefitSummary) \(facts.combinedSource)"
                      ) {
                result.downgradedFromAction = .mergeInto
                result.decision = .createNew(offer: fallbackOffer)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_reward_voucher_tier",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "merge_into(\(target.alias))",
                    after: "create_new",
                    note: voucherConflict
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

            // Invariant 2b: Cross-card-kind, cross-period, or cross-tier conflict on progress updates
            if let cardConflict = detectCardKindConflict(
                targetText: "\(target.title) \(target.benefitSummary)",
                incomingText: facts.combinedSource
            ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "卡种不一致，已阻止误更新（\(cardConflict)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.card_kind_conflict",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: "\(target.alias)",
                    after: "reject",
                    note: cardConflict
                ))
                return result
            }
            if target.offerKind == .campaign,
               let periodConflict = detectPeriodConflict(
                   sourceText: facts.combinedSource,
                   receivedAt: input.receivedAt,
                   targetPeriodKey: target.periodKey,
                   targetHintText: "\(target.title) \(target.benefitSummary)",
                   targetExpireDateISO: target.expireDateISO
               ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "活动周期不一致（\(periodConflict)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_period_conflict",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: "\(target.alias)",
                    after: "reject",
                    note: periodConflict
                ))
                return result
            }
            if target.offerKind == .campaign,
               let tierConflict = detectTargetTierConflict(
                   target: target,
                   incomingOffer: nil,
                   sourceText: facts.combinedSource
               ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "消费门槛档位不一致（\(tierConflict)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_campaign_target",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: "\(target.alias)",
                    after: "reject",
                    note: tierConflict
                ))
                return result
            }
            if target.offerKind == .reward,
               let voucherConflict = detectRewardVoucherTierConflict(
                   targetText: "\(target.title) \(target.benefitSummary)",
                   incomingText: facts.combinedSource
               ) {
                result.downgradedFromAction = .progressUpdate
                result.decision = .reject(intent: "other_noise", reason: "立减券档位不一致（\(voucherConflict)）")
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_reward_voucher_tier",
                    stage: .stateTransitionGuard,
                    action: .rejected,
                    field: "decision.targetAlias",
                    before: "\(target.alias)",
                    after: "reject",
                    note: voucherConflict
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

            if let cardConflict = detectCardKindConflict(
                targetText: "\(target.title) \(target.benefitSummary)",
                incomingText: "\(newReward?.title ?? "") \(newReward?.benefitSummary ?? "") \(facts.combinedSource)"
            ) {
                result.downgradedFromAction = .completeAndReward
                result.decision = (newReward?.isDeal == true) ? .createNew(offer: newReward!) : .reject(intent: "other_noise", reason: cardConflict)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.card_kind_conflict",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias))",
                    after: result.decision.actionKind.rawValue,
                    note: cardConflict
                ))
                return result
            }

            if target.offerKind == .campaign,
               let periodConflict = detectPeriodConflict(
                   sourceText: facts.combinedSource,
                   receivedAt: input.receivedAt,
                   targetPeriodKey: target.periodKey,
                   targetHintText: "\(target.title) \(target.benefitSummary)",
                   targetExpireDateISO: target.expireDateISO
               ) {
                result.downgradedFromAction = .completeAndReward
                result.decision = (newReward?.isDeal == true) ? .createNew(offer: newReward!) : .reject(intent: "other_noise", reason: periodConflict)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.cross_period_conflict",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias))",
                    after: result.decision.actionKind.rawValue,
                    note: periodConflict
                ))
                return result
            }

            if target.offerKind == .campaign,
               let tierConflict = detectTargetTierConflict(
                   target: target,
                   incomingOffer: newReward,
                   sourceText: facts.combinedSource
               ) {
                result.downgradedFromAction = .completeAndReward
                result.decision = (newReward?.isDeal == true) ? .createNew(offer: newReward!) : .reject(intent: "other_noise", reason: tierConflict)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_campaign_target",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias))",
                    after: result.decision.actionKind.rawValue,
                    note: tierConflict
                ))
                return result
            }
            if target.offerKind == .reward,
               let voucherConflict = detectRewardVoucherTierConflict(
                   targetText: "\(target.title) \(target.benefitSummary)",
                   incomingText: "\(newReward?.title ?? "") \(newReward?.benefitSummary ?? "") \(facts.combinedSource)"
               ) {
                result.downgradedFromAction = .completeAndReward
                result.decision = (newReward?.isDeal == true) ? .createNew(offer: newReward!) : .reject(intent: "other_noise", reason: voucherConflict)
                result.validationTrace.append(RuleAuditEvent(
                    ruleID: "state_guard.conflicting_reward_voucher_tier",
                    stage: .stateTransitionGuard,
                    action: .overrodeField,
                    field: "decision.action",
                    before: "complete_and_reward(\(target.alias))",
                    after: result.decision.actionKind.rawValue,
                    note: voucherConflict
                ))
                return result
            }

            return result
        }
    }

    // MARK: - Helpers

    /// Detects explicit debit-card vs credit-card mismatch between target deal and incoming offer.
    internal static func detectCardKindConflict(targetText: String, incomingText: String) -> String? {
        func classify(_ text: String) -> String? {
            let hasDebit = text.contains("借记卡") || text.contains("储蓄卡")
            let hasCredit = text.contains("信用卡") || text.contains("贷记卡")
            if hasDebit && !hasCredit { return "debit" }
            if hasCredit && !hasDebit { return "credit" }
            return nil
        }
        guard let tKind = classify(targetText),
              let iKind = classify(incomingText),
              tKind != iKind else {
            return nil
        }
        return "Card kind mismatch: target=\(tKind) vs incoming=\(iKind)"
    }

    private static let voucherTierRegex = try! NSRegularExpression(
        pattern: #"满\s*(\d[\d,]*(?:\.\d+)?)\s*元?\s*(?:可用|可|即可|直接)?\s*(?:立减|直减|即减|减)\s*(\d[\d,]*(?:\.\d+)?)\s*(?:元|块)?"#
    )

    /// Detects distinct instant-voucher spend/discount tiers (e.g. `满50减10` vs `满100减30`) on `.reward` deals.
    internal static func detectRewardVoucherTierConflict(targetText: String, incomingText: String) -> String? {
        func extractPairs(_ text: String) -> [(threshold: Double, discount: Double)] {
            let ns = NSRange(text.startIndex..<text.endIndex, in: text)
            var out: [(Double, Double)] = []
            for m in voucherTierRegex.matches(in: text, range: ns) {
                guard let r1 = Range(m.range(at: 1), in: text),
                      let r2 = Range(m.range(at: 2), in: text),
                      let th = Double(text[r1].replacingOccurrences(of: ",", with: "")),
                      let disc = Double(text[r2].replacingOccurrences(of: ",", with: "")),
                      th > 0, disc > 0 else { continue }
                out.append((th, disc))
            }
            return out
        }
        let targetPairs = extractPairs(targetText)
        let incomingPairs = extractPairs(incomingText)
        guard !targetPairs.isEmpty, !incomingPairs.isEmpty else { return nil }
        for tp in targetPairs {
            for ip in incomingPairs {
                let thRatio = abs(tp.threshold - ip.threshold) / max(tp.threshold, ip.threshold)
                let discRatio = abs(tp.discount - ip.discount) / max(tp.discount, ip.discount)
                if thRatio <= 0.25 && discRatio <= 0.25 {
                    return nil
                }
            }
        }
        let t0 = targetPairs[0]
        let i0 = incomingPairs[0]
        return "Reward voucher tier mismatch: target=满\(t0.threshold)减\(t0.discount) vs incoming=满\(i0.threshold)减\(i0.discount)"
    }

    /// Detects >25% spend/count target tier mismatch between an existing campaign card and incoming text/offer.
    /// Prefers deterministic source-text parsing over small-model extracted `campaignDetails` so dropped `万`
    /// multipliers or mis-tagged units never cause false negatives or false positives.
    internal static func detectTargetTierConflict(
        target: ActiveDealContextCard,
        incomingOffer: DealAnalysisResult?,
        sourceText: String
    ) -> String? {
        let resolvedTargetSpec: (value: Double, unit: ProgressUnit)? = {
            if let parsed = OfferCampaignParser.extractDeterministicCampaignTarget(from: "\(target.title) \(target.benefitSummary)"),
               parsed.targetValue > 0 {
                return (parsed.targetValue, parsed.unit)
            }
            if let targetVal = target.targetValue, targetVal > 0, let targetUnit = target.progressUnit {
                return (targetVal, targetUnit)
            }
            return nil
        }()
        let resolvedIncomingSpec: (value: Double, unit: ProgressUnit)? = {
            if let parsed = OfferCampaignParser.extractDeterministicCampaignTarget(from: sourceText),
               parsed.targetValue > 0 {
                return (parsed.targetValue, parsed.unit)
            }
            let probe = [incomingOffer?.title ?? "", incomingOffer?.benefitSummary ?? ""].joined(separator: " ")
            if let parsed = OfferCampaignParser.extractDeterministicCampaignTarget(from: probe),
               parsed.targetValue > 0 {
                return (parsed.targetValue, parsed.unit)
            }
            if let camp = incomingOffer?.campaignDetails, camp.effectiveTarget > 0 {
                return (camp.effectiveTarget, camp.progressUnit)
            }
            return nil
        }()
        guard let tSpec = resolvedTargetSpec,
              let iSpec = resolvedIncomingSpec,
              tSpec.unit == iSpec.unit else {
            return nil
        }
        let ratio = abs(iSpec.value - tSpec.value) / max(tSpec.value, iSpec.value)
        if ratio > 0.25 {
            return "Campaign target differs by >25% (target=\(tSpec.value) vs incoming=\(iSpec.value))"
        }
        return nil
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

    internal static func detectPeriodConflict(
        sourceText: String,
        receivedAt: Date,
        targetPeriodKey: String?,
        targetHintText: String = "",
        targetExpireDateISO: String? = nil
    ) -> String? {
        let anchorYear = Calendar(identifier: .gregorian).component(.year, from: receivedAt)
        let targetKeyNormalized: String? = {
            if let periodKey = targetPeriodKey,
               periodKey.count == 7,
               periodKey.contains("-") {
                let parts = periodKey.split(separator: "-")
                if parts.count == 2,
                   let targetYear = Int(parts[0]),
                   let targetMonth = Int(parts[1]) {
                    return String(format: "%04d-%02d", targetYear, targetMonth)
                }
            }
            // Fallback for one-time monthly campaigns lacking `periodKey`: infer from explicit month in
            // target title/summary (e.g. "8月消费达标礼") anchored to `expireDateISO` year when present.
            if !targetHintText.isEmpty {
                let targetYearAnchor: Int = {
                    if let iso = targetExpireDateISO, iso.count >= 4, let y = Int(iso.prefix(4)) {
                        return y
                    }
                    return anchorYear
                }()
                let nsHint = NSRange(targetHintText.startIndex..<targetHintText.endIndex, in: targetHintText)
                let hintMatches = explicitMonthRegex.matches(in: targetHintText, range: nsHint)
                var targetMonths: Set<String> = []
                for m in hintMatches {
                    let year: Int
                    if m.range(at: 1).location != NSNotFound,
                       let r1 = Range(m.range(at: 1), in: targetHintText),
                       let parsedYear = Int(targetHintText[r1]) {
                        year = parsedYear
                    } else {
                        year = targetYearAnchor
                    }
                    if let r2 = Range(m.range(at: 2), in: targetHintText),
                       let parsedMonth = Int(targetHintText[r2]) {
                        targetMonths.insert(String(format: "%04d-%02d", year, parsedMonth))
                    }
                }
                if targetMonths.count == 1 {
                    return targetMonths.first
                }
            }
            return nil
        }()

        guard let targetKeyNormalized else { return nil }

        let nsRange = NSRange(sourceText.startIndex..<sourceText.endIndex, in: sourceText)
        let matches = explicitMonthRegex.matches(in: sourceText, range: nsRange)
        guard !matches.isEmpty else { return nil }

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
        if !mentionedMonths.isEmpty && !mentionedMonths.contains(targetKeyNormalized) {
            return "Incoming period \(mentionedMonths.sorted().joined(separator: ",")) != target period \(targetKeyNormalized)"
        }
        return nil
    }
}
