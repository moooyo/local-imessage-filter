import Foundation
import FoundationModels

/// Unified Active-Deal RAG State Machine orchestrating RTT-adaptive inference:
/// - **Local / Edge (Apple 3B, Local/LAN oMLX):** Stage A `StateRouter` (~60 tok) → Stage B narrow `TypedActionExtractor`
///   (zero extraction tokens on `.reject`).
/// - **Public Cloud APIs (Anthropic / OpenAI / Gemini):** Single-pass decision + payload in 1 HTTP roundtrip.
/// Every emitted decision passes through Stage 6 `StateTransitionGuardStage` before touching SQLite.
public enum OfferStateMachine {
    static func routerSystemInstructions(for channelProfile: ChannelProfile = .manual) -> String {
        """
        你是 DealRadar 银行/卡组织/支付平台/航司优惠状态机路由器。请结合新消息与 `<active_deals>` 中已有记录（短编号 D1..D4），严格五选一输出动作 `action`：

        1. `create_new`：目标机构（银行/卡组织/支付平台/航司）的新优惠券、新立减、新消费达标活动，且与 `<active_deals>` 中记录不属于同一活动（不同机构、不同月份期次如 8月 vs 9月 / 2027年1月 vs 2026-12、不同消费门槛档位如满5000返30 vs 满20000返120、不同限定地区如上海 vs 北京、不同卡种或不同独立券码，均必须选 `create_new`；绝不能因为与 D1 不同机构就选 `reject`）。
        2. `merge_into`：与 `<active_deals>` 中某条 `D1..D4` 描述**同一机构、同一期次、同一核心优惠力度与门槛的同一个活动**——既包括跨渠道复述/口语转述（例如已有官方短信，新消息是微信群友口语简称、小程序卡片或海报重发同一活动，哪怕标题详略不同或一方省略截止日），也包括补充直达链接/入口、延期截止时间或补充细则。只要核心机构+期次+门槛力度本质一致即选 `merge_into` 并填对应 `D1..D4`；若存在不同月份、不同门槛档位、不同地区或不同券码则选 `create_new`。
        3. `progress_update`：播报 `<active_deals>` 中某条活动 `D1..D4` 当前的累计进度（如「已累计消费12500元，还差7500元」「已完成4笔，再消费2笔达标」「已完成2次有效乘机，再飞1次获赠」）。凡是原文仍写「还差/再消费/再飞」尚未达标，必须选 `progress_update`，绝不选 `complete_and_reward`。
        4. `complete_and_reward`：明确宣布 `<active_deals>` 中某条活动 `D1..D4` 已全部达标/已完成/奖励已解锁并提醒领取或附带兑换码。注意：「您已成功报名某活动」只是报名回执，必须选 `reject`，绝不是 `complete_and_reward`。
        5. `reject`：非目标优惠或无需操作的消息。

        【统一策略边界（PolicyCompiler 编译）】
        \(PolicyCompiler.compileTriageClauses(for: channelProfile))

        【硬性约束】
        - 仅当 `action` 为 `merge_into` / `progress_update` / `complete_and_reward` 时填写 `targetAlias`（`D1`..`D4`）；`create_new` 和 `reject` 必须留空 `""`。
        - 严禁跨机构引用（例如工商银行消息绝不能引用招商银行的 D1，应直接选 `create_new`）。
        """
    }

    static let mergeDeltaInstructions = """
    你正在把一条补充消息合并到用户已有的优惠记录中。请只提取本消息相比已有记录**新增或更新**的信息（切勿编造原文未出现的链接或兑换码）：
    - updatedBenefitSummary：若本消息对力度描述更完整，写更新后的一句话摘要，否则空字符串。
    - additionalConditions：新增的限制条件数组，无则空数组。
    - extendedExpireTime：若本消息明确给出了更新/延长的截止时间，填 YYYY-MM-DD 或 YYYY-MM-DD HH:mm，否则空字符串。
    - codesAndPassphrases：本消息原文中出现的纯优惠码/口令，无则空数组。
    - links：本消息原文中出现的精确 URL，无则空数组。
    - note：一句简短中文概括补充了什么内容。
    """

    /// Formats Top-4 `ActiveDealContextCard`s into a compact `<active_deals>` User Prompt tail block
    /// (never placed inside the static System Prompt so KV prefix caches remain 100% warm).
    public static func formatActiveDealsContextBlock(_ activeDeals: [ActiveDealContextCard]) -> String {
        guard !activeDeals.isEmpty else { return "" }
        let lines = activeDeals.prefix(4).map(\.promptLine).joined(separator: "\n")
        return """
        <active_deals count="\(min(4, activeDeals.count))">
        \(lines)
        </active_deals>
        """
    }

    public static func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        scope: OfferDecisionScope = .automatic,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        activeMode: AIEngineMode,
        appleOnDeviceBackend: AppleOnDeviceBackend,
        applePCCBackend: ApplePCCBackend,
        cloudBackend: CloudAPIBackend
    ) async throws -> OfferDecisionEnvelope {
        let topology = StateExecutionTopology.recommended(for: settings, mode: activeMode)
        let tier: RoutingTier = (activeMode == .appleOnDevice) ? .tier1Edge : .tier2Cloud
        let activeBackend: any AIInferenceBackend = switch activeMode {
        case .appleOnDevice: appleOnDeviceBackend
        case .applePCC: applePCCBackend
        case .cloudAPI: cloudBackend
        }
        let providerLabel: String = switch activeMode {
        case .appleOnDevice: "本机 Apple AI · StateMachine"
        case .applePCC: "Apple 私有云计算 · StateMachine"
        case .cloudAPI:
            settings.isLocalOrLANEndpoint
                ? "局域网 AI · \(settings.cloudModel)"
                : "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"
        }

        // Targeted progress extraction: user explicitly opened a tracked campaign and pasted text/screenshot.
        // Skip the 5-way StateRouter and run Stage-B progress extraction directly against `targetCard`.
        if case .targetedProgress(let targetCard) = scope {
            let snapshot = try await extractProgressSnapshot(
                input: input,
                target: targetCard,
                ocrText: ocrText,
                routerConfidence: 1.0,
                settings: settings,
                backend: activeBackend
            )
            let rawEnvelope = OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: targetCard.dealID,
                    targetAlias: targetCard.alias,
                    snapshot: snapshot
                ),
                routingTier: tier,
                executionTopology: topology,
                confidence: snapshot.confidence,
                providerName: providerLabel
            )
            return StateTransitionGuardStage.apply(
                to: rawEnvelope,
                input: input,
                facts: facts,
                activeDeals: activeDeals.isEmpty ? [targetCard] : activeDeals
            )
        }

        // Tier 0 (<1ms, 0 tokens): pure transaction/balance alerts without progress cues reject immediately.
        if input.channelProfile.enablesPureTransactionShortCircuit
            && input.imageURLs.isEmpty
            && facts.isPureTransaction
            && !containsExplicitCampaignProgressCue(in: input.text) {
            OfferIntelligenceEngine.currentRecorder?.record(.pureTransactionShortCircuit(input: input))
            return OfferDecisionEnvelope(
                decision: .reject(intent: "other_noise", reason: "普通消费/交易变动提醒，无优惠或活动信息"),
                routingTier: .tier0Deterministic,
                executionTopology: topology,
                confidence: 0.99,
                providerName: "Tier-0 Deterministic Guard"
            )
        }

        // Universal fast path: when there are NO active deals retrieved, skip StateRouter / single-pass router
        // bloat and run focused single-offer extraction directly across both local and public cloud backends.
        if activeDeals.isEmpty {
            let analyzed = try await activeBackend.analyzeSingle(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings,
                skipStage1Triage: true
            )
            let rawEnvelope: OfferDecisionEnvelope = analyzed.isDeal
                ? OfferDecisionEnvelope(
                    decision: .createNew(offer: analyzed),
                    routingTier: tier,
                    executionTopology: topology,
                    confidence: analyzed.confidence,
                    providerName: analyzed.providerName,
                    validationTrace: analyzed.validationTrace
                )
                : OfferDecisionEnvelope(
                    decision: .reject(intent: "other_noise", reason: analyzed.reason),
                    routingTier: tier,
                    executionTopology: topology,
                    confidence: analyzed.confidence,
                    providerName: analyzed.providerName,
                    validationTrace: analyzed.validationTrace
                )
            return StateTransitionGuardStage.apply(
                to: rawEnvelope,
                input: input,
                facts: facts,
                activeDeals: activeDeals
            )
        }

        let rawEnvelope: OfferDecisionEnvelope
        switch topology {
        case .twoStageLocal:
            rawEnvelope = try await runTwoStageLocal(
                input: input,
                activeDeals: activeDeals,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings,
                activeMode: activeMode,
                tier: tier,
                appleOnDeviceBackend: appleOnDeviceBackend,
                applePCCBackend: applePCCBackend,
                cloudBackend: cloudBackend
            )
        case .singlePassCloud:
            rawEnvelope = try await runSinglePassCloud(
                input: input,
                activeDeals: activeDeals,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings,
                cloudBackend: cloudBackend
            )
        }

        return StateTransitionGuardStage.apply(
            to: rawEnvelope,
            input: input,
            facts: facts,
            activeDeals: activeDeals
        )
    }

    // MARK: - Topology A: Two-Stage Local / Edge (Apple 3B & LAN oMLX; RTT ≈ 0ms)

    private static func runTwoStageLocal(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        activeMode: AIEngineMode,
        tier: RoutingTier,
        appleOnDeviceBackend: AppleOnDeviceBackend,
        applePCCBackend: ApplePCCBackend,
        cloudBackend: CloudAPIBackend
    ) async throws -> OfferDecisionEnvelope {
        let backend: any AIInferenceBackend = switch activeMode {
        case .appleOnDevice: appleOnDeviceBackend
        case .applePCC: applePCCBackend
        case .cloudAPI: cloudBackend
        }
        let providerLabel: String = switch activeMode {
        case .appleOnDevice: "本机 Apple AI · StateMachine"
        case .applePCC: "Apple 私有云计算 · StateMachine"
        case .cloudAPI:
            settings.isLocalOrLANEndpoint
                ? "局域网 AI · \(settings.cloudModel)"
                : "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"
        }

        // Stage A: Compact ~60-token StateRouter
        let routerVerdict = try await runStateRouter(
            input: input,
            activeDeals: activeDeals,
            facts: facts,
            settings: settings,
            activeMode: activeMode,
            cloudBackend: cloudBackend
        )

        let byAlias = Dictionary(uniqueKeysWithValues: activeDeals.map { ($0.alias.uppercased(), $0) })
        let normalizedAlias = routerVerdict.targetAlias.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        // Universal pure enrollment-receipt guard: a confirmation receipt ("您已成功报名...") with zero
        // progress numbers, zero links/codes, and zero reward terms must never mutate an active deal ledger.
        if routerVerdict.action != .reject && OfferGuardPredicates.isPureEnrollmentReceipt(in: facts.combinedSource) {
            return OfferDecisionEnvelope(
                decision: .reject(intent: "enrollment_receipt", reason: "单纯报名成功回执，无新增优惠或消费进度数值"),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: max(routerVerdict.confidence, 0.92),
                providerName: providerLabel
            )
        }

        switch routerVerdict.action {
        case .reject:
            // Zero Stage-B extraction tokens!
            // Preserve the unmistakable manual-claim completion reward rescue guard.
            if OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
                sender: input.sender,
                sourceText: "\(input.text)\n\(facts.ocrWithQR)"
            ) {
                let analyzed = try await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                )
                if analyzed.isDeal {
                    if let matchingTarget = activeDeals.first(where: { $0.issuerName == analyzed.issuerName && $0.offerKind == .campaign }) {
                        return OfferDecisionEnvelope(
                            decision: .completeAndReward(
                                targetDealID: matchingTarget.dealID,
                                targetAlias: matchingTarget.alias,
                                completionNote: analyzed.benefitSummary.isEmpty ? analyzed.title : analyzed.benefitSummary,
                                newReward: analyzed
                            ),
                            routingTier: tier,
                            executionTopology: .twoStageLocal,
                            confidence: max(routerVerdict.confidence, analyzed.confidence),
                            providerName: analyzed.providerName,
                            validationTrace: analyzed.validationTrace
                        )
                    }
                    return OfferDecisionEnvelope(
                        decision: .createNew(offer: analyzed),
                        routingTier: tier,
                        executionTopology: .twoStageLocal,
                        confidence: analyzed.confidence,
                        providerName: analyzed.providerName,
                        validationTrace: analyzed.validationTrace
                    )
                }
            }

            // Two-stage local/edge safety net: when the compact 5-way StateRouter rejects a message that carries
            // a verified URL and a known target institution (and is not an enrollment receipt or pure txn),
            // verify with Stage-2 single extraction (which achieves ~100% accuracy on holdout) to avoid
            // cross-issuer/supplement false rejects on small 3B/4B local models.
            let combinedRejectCheck = "\(input.text)\n\(facts.ocrWithQR)"
            if !facts.extractedURLs.isEmpty
                && !OfferGuardPredicates.isPureEnrollmentReceipt(in: combinedRejectCheck)
                && (facts.issuerHints.senderIssuer != nil || IssuerRegistry.findFirstKnownIssuer(in: combinedRejectCheck) != nil) {
                let verified = try await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                )
                if verified.isDeal {
                    if let mergeTarget = findDeterministicSupplementMergeTarget(
                        for: verified,
                        sourceText: combinedRejectCheck,
                        receivedAt: input.receivedAt,
                        activeDeals: activeDeals
                    ) {
                        let delta = await extractMergeDelta(
                            input: input,
                            target: mergeTarget,
                            facts: facts,
                            fallbackOffer: verified,
                            settings: settings,
                            activeMode: activeMode,
                            cloudBackend: cloudBackend
                        )
                        return OfferDecisionEnvelope(
                            decision: .mergeInto(
                                targetDealID: mergeTarget.dealID,
                                targetAlias: mergeTarget.alias,
                                delta: delta,
                                fallbackOffer: verified
                            ),
                            routingTier: tier,
                            executionTopology: .twoStageLocal,
                            confidence: verified.confidence,
                            providerName: verified.providerName,
                            validationTrace: verified.validationTrace
                        )
                    }
                    return OfferDecisionEnvelope(
                        decision: .createNew(offer: verified),
                        routingTier: tier,
                        executionTopology: .twoStageLocal,
                        confidence: verified.confidence,
                        providerName: verified.providerName,
                        validationTrace: verified.validationTrace
                    )
                }
            }

            return OfferDecisionEnvelope(
                decision: .reject(intent: routerVerdict.messageType, reason: routerVerdict.reason),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: routerVerdict.confidence,
                providerName: providerLabel
            )

        case .createNew:
            let analyzed = try await backend.analyzeSingle(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings,
                skipStage1Triage: true
            )
            if !analyzed.isDeal {
                return OfferDecisionEnvelope(
                    decision: .reject(intent: routerVerdict.messageType, reason: analyzed.reason),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: analyzed.confidence,
                    providerName: analyzed.providerName,
                    validationTrace: analyzed.validationTrace
                )
            }
            if let mergeTarget = findDeterministicSupplementMergeTarget(
                for: analyzed,
                sourceText: facts.combinedSource,
                receivedAt: input.receivedAt,
                activeDeals: activeDeals
            ) {
                let delta = await extractMergeDelta(
                    input: input,
                    target: mergeTarget,
                    facts: facts,
                    fallbackOffer: analyzed,
                    settings: settings,
                    activeMode: activeMode,
                    cloudBackend: cloudBackend
                )
                return OfferDecisionEnvelope(
                    decision: .mergeInto(
                        targetDealID: mergeTarget.dealID,
                        targetAlias: mergeTarget.alias,
                        delta: delta,
                        fallbackOffer: analyzed
                    ),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: max(routerVerdict.confidence, analyzed.confidence),
                    providerName: analyzed.providerName,
                    validationTrace: analyzed.validationTrace
                )
            }
            return OfferDecisionEnvelope(
                decision: .createNew(offer: analyzed),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: analyzed.confidence,
                providerName: analyzed.providerName,
                validationTrace: analyzed.validationTrace
            )

        case .mergeInto:
            let targetCard = byAlias[normalizedAlias]
            let fallbackOffer = try await backend.analyzeSingle(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings,
                skipStage1Triage: true
            )
            guard let targetCard else {
                // Unknown alias — let StateTransitionGuardStage record the audit downgrade cleanly.
                return OfferDecisionEnvelope(
                    decision: .mergeInto(
                        targetDealID: UUID(),
                        targetAlias: normalizedAlias,
                        delta: OfferMergeDelta(note: routerVerdict.reason),
                        fallbackOffer: fallbackOffer
                    ),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: routerVerdict.confidence,
                    providerName: fallbackOffer.providerName,
                    validationTrace: fallbackOffer.validationTrace
                )
            }
            let delta = await extractMergeDelta(
                input: input,
                target: targetCard,
                facts: facts,
                fallbackOffer: fallbackOffer,
                settings: settings,
                activeMode: activeMode,
                cloudBackend: cloudBackend
            )
            return OfferDecisionEnvelope(
                decision: .mergeInto(
                    targetDealID: targetCard.dealID,
                    targetAlias: targetCard.alias,
                    delta: delta,
                    fallbackOffer: fallbackOffer
                ),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: max(routerVerdict.confidence, fallbackOffer.confidence),
                providerName: fallbackOffer.providerName,
                validationTrace: fallbackOffer.validationTrace
            )

        case .progressUpdate:
            // Pure enrollment receipt (no progress numbers/actions) must never mutate a campaign ledger.
            if OfferGuardPredicates.isPureEnrollmentReceipt(in: facts.combinedSource) {
                return OfferDecisionEnvelope(
                    decision: .reject(intent: "enrollment_receipt", reason: "单纯报名成功回执，不包含消费进度数值"),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: max(routerVerdict.confidence, 0.92),
                    providerName: providerLabel
                )
            }
            guard let targetCard = byAlias[normalizedAlias] else {
                return OfferDecisionEnvelope(
                    decision: .progressUpdate(
                        targetDealID: UUID(),
                        targetAlias: normalizedAlias,
                        snapshot: OfferProgressSnapshot(summaryNote: routerVerdict.reason, confidence: routerVerdict.confidence)
                    ),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: routerVerdict.confidence,
                    providerName: providerLabel
                )
            }
            // Cross-issuer or cross-period guard on `.progressUpdate`: if the incoming message belongs to
            // a DIFFERENT canonical institution or announces a DIFFERENT billing period without a live progress
            // broadcast cue, route it through Stage-2 extraction as a brand-new offer instead of corrupting
            // (or falsely rejecting against) the wrong active deal.
            let isCrossIssuerProgress = StateTransitionGuardStage.detectCrossIssuerConflict(
                incomingIssuer: "",
                facts: facts,
                targetIssuer: targetCard.issuerName
            ) != nil
            let isCrossPeriodNewCampaign = targetCard.offerKind == .campaign
                && StateTransitionGuardStage.detectPeriodConflict(
                    sourceText: facts.combinedSource,
                    receivedAt: input.receivedAt,
                    targetPeriodKey: targetCard.periodKey,
                    targetHintText: "\(targetCard.title) \(targetCard.benefitSummary)",
                    targetExpireDateISO: targetCard.expireDateISO
                ) != nil
                && !containsLiveProgressBroadcastCue(in: facts.combinedSource)
            let isCrossTierNewCampaign = targetCard.offerKind == .campaign
                && StateTransitionGuardStage.detectTargetTierConflict(
                    target: targetCard,
                    incomingOffer: nil,
                    sourceText: facts.combinedSource
                ) != nil
                && !containsLiveProgressBroadcastCue(in: facts.combinedSource)
            let isCardKindMismatchNewOffer = StateTransitionGuardStage.detectCardKindConflict(
                targetText: "\(targetCard.title) \(targetCard.benefitSummary)",
                incomingText: facts.combinedSource
            ) != nil
            let isRewardVoucherTierMismatch = targetCard.offerKind == .reward
                && StateTransitionGuardStage.detectRewardVoucherTierConflict(
                    targetText: "\(targetCard.title) \(targetCard.benefitSummary)",
                    incomingText: facts.combinedSource
                ) != nil
            let isCurrencyUnitMismatchNewOffer: Bool = {
                guard targetCard.progressUnit == .usd,
                      !containsLiveProgressBroadcastCue(in: facts.combinedSource) else { return false }
                let mentionsUSD = facts.combinedSource.range(of: #"(?:美元|美金|USD|\$)"#, options: [.regularExpression, .caseInsensitive]) != nil
                let mentionsCNY = facts.combinedSource.range(of: #"\d+\s*元"#, options: .regularExpression) != nil
                return mentionsCNY && !mentionsUSD
            }()
            if isCrossIssuerProgress || isCrossPeriodNewCampaign || isCrossTierNewCampaign || isCardKindMismatchNewOffer || isRewardVoucherTierMismatch || isCurrencyUnitMismatchNewOffer {
                let analyzed = try await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                )
                if analyzed.isDeal {
                    return OfferDecisionEnvelope(
                        decision: .createNew(offer: analyzed),
                        routingTier: tier,
                        executionTopology: .twoStageLocal,
                        confidence: analyzed.confidence,
                        providerName: analyzed.providerName,
                        validationTrace: analyzed.validationTrace
                    )
                }
            }
            let snapshot = try await extractProgressSnapshot(
                input: input,
                target: targetCard,
                ocrText: ocrText,
                routerConfidence: routerVerdict.confidence,
                settings: settings,
                backend: backend
            )
            // Supplement/extension rescue: if a `.progressUpdate`-routed message has NO numeric progress
            // value and NO live progress broadcast cue, yet explicitly supplements or extends `targetCard`
            // (e.g. deadline extension or direct-link follow-up), promote cleanly to `.mergeInto`.
            if snapshot.currentValue == nil
                && !snapshot.isCompleted
                && !containsLiveProgressBroadcastCue(in: facts.combinedSource)
                && facts.combinedSource.range(
                    of: #"(?:补充|直达(?:报名)?链接|直达入口|发出来了|延长至|延期至|温馨补充)"#,
                    options: .regularExpression
                ) != nil {
                let fallbackOffer = try await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                )
                if fallbackOffer.isDeal {
                    let delta = await extractMergeDelta(
                        input: input,
                        target: targetCard,
                        facts: facts,
                        fallbackOffer: fallbackOffer,
                        settings: settings,
                        activeMode: activeMode,
                        cloudBackend: cloudBackend
                    )
                    return OfferDecisionEnvelope(
                        decision: .mergeInto(
                            targetDealID: targetCard.dealID,
                            targetAlias: targetCard.alias,
                            delta: delta,
                            fallbackOffer: fallbackOffer
                        ),
                        routingTier: tier,
                        executionTopology: .twoStageLocal,
                        confidence: max(routerVerdict.confidence, fallbackOffer.confidence),
                        providerName: fallbackOffer.providerName,
                        validationTrace: fallbackOffer.validationTrace
                    )
                }
            }
            // Deterministic promotion: if a progress-routed message actually announces full completion
            // WITH a manual-claim reward/voucher code, promote cleanly to `.completeAndReward` so the
            // user never misses an expiring voucher code.
            if (snapshot.isCompleted || facts.hasExplicitCompletionNoticeCue)
                && OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
                    sender: input.sender,
                    sourceText: "\(input.text)\n\(facts.ocrWithQR)"
                ) {
                let linkedReward = try? await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                )
                return OfferDecisionEnvelope(
                    decision: .completeAndReward(
                        targetDealID: targetCard.dealID,
                        targetAlias: targetCard.alias,
                        completionNote: snapshot.summaryNote.isEmpty ? routerVerdict.reason : snapshot.summaryNote,
                        newReward: (linkedReward?.isDeal == true) ? linkedReward : nil
                    ),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: max(routerVerdict.confidence, linkedReward?.confidence ?? 0),
                    providerName: linkedReward?.providerName ?? providerLabel,
                    validationTrace: linkedReward?.validationTrace ?? []
                )
            }
            return OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: targetCard.dealID,
                    targetAlias: targetCard.alias,
                    snapshot: snapshot
                ),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: snapshot.confidence,
                providerName: providerLabel
            )

        case .completeAndReward:
            let hasRewardAction = !facts.extractedURLs.isEmpty
                || !facts.codeAnchors.isEmpty
                || OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
                    sender: input.sender,
                    sourceText: "\(input.text)\n\(facts.ocrWithQR)"
                )
            var linkedReward: DealAnalysisResult?
            if hasRewardAction {
                if let analyzed = try? await backend.analyzeSingle(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: facts,
                    settings: settings,
                    skipStage1Triage: true
                ), analyzed.isDeal {
                    linkedReward = analyzed
                }
            }
            let targetID = byAlias[normalizedAlias]?.dealID ?? UUID()
            let resolvedAlias = byAlias[normalizedAlias]?.alias ?? normalizedAlias
            let completionNote = linkedReward?.benefitSummary.isEmpty == false
                ? linkedReward!.benefitSummary
                : routerVerdict.reason
            return OfferDecisionEnvelope(
                decision: .completeAndReward(
                    targetDealID: targetID,
                    targetAlias: resolvedAlias,
                    completionNote: completionNote,
                    newReward: linkedReward
                ),
                routingTier: tier,
                executionTopology: .twoStageLocal,
                confidence: routerVerdict.confidence,
                providerName: linkedReward?.providerName ?? providerLabel,
                validationTrace: linkedReward?.validationTrace ?? []
            )
        }
    }

    // MARK: - Stage A StateRouter

    private static func runStateRouter(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        activeMode: AIEngineMode,
        cloudBackend: CloudAPIBackend
    ) async throws -> (action: OfferDecisionActionKind, targetAlias: String, messageType: String, confidence: Double, reason: String) {
        let baseBody = OfferPromptBuilder.buildCloudUserPromptBody(
            input: input,
            ocrText: facts.ocrWithQR,
            facts: facts
        )
        let activeBlock = formatActiveDealsContextBlock(activeDeals)
        let userPrompt = activeBlock.isEmpty ? baseBody : "\(baseBody)\n\n\(activeBlock)"

        let routerInstructions = routerSystemInstructions(for: input.channelProfile)
        switch activeMode {
        case .appleOnDevice, .applePCC:
            let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            guard model.isAvailable else {
                throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用"])
            }
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 120)
            let verdict: AFMStateRouterVerdict = try await AppleOnDeviceBackend.executeWithGuardrailFallback(
                promptBody: userPrompt,
                hasVisionAttachments: false
            ) { body, _, expand in
                let opt = expand
                    ? GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)
                    : options
                let session = LanguageModelSession(model: model, instructions: routerInstructions)
                return try await session.respond(to: body, generating: AFMStateRouterVerdict.self, options: opt).content
            }
            return (
                action: verdict.action.canonicalAction,
                targetAlias: verdict.targetAlias,
                messageType: verdict.intent.canonicalIntent.rawValue,
                confidence: verdict.confidence,
                reason: verdict.reason
            )

        case .cloudAPI:
            let apiKey = cloudBackend.transport.resolveAPIKey(for: settings)
            if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
                throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先配置云端 API Key"])
            }
            let systemPrompt = """
            \(routerInstructions)
            严格只返回合法 JSON 对象：
            {"action": "reject|create_new|merge_into|progress_update|complete_and_reward", "targetAlias": "D1或空字符串", "messageType": "actionable_deal|card_or_limit_ad|enrollment_receipt|auto_credited_notice|insurance_or_wealth|other_noise", "confidence": 0.9, "reason": "简短中文理由"}
            """
            let payload: CloudStateRouterPayload = try await CloudJSONUtilities.withRetry(maxAttempts: 3) {
                let raw = try await cloudBackend.transport.invoke(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: userPrompt,
                    imageURLs: input.imageURLs,
                    maxTokens: 224,
                    schemaName: "state_router",
                    jsonSchema: CloudJSONSchemaSpec.stateRouter(),
                    allowThinking: false
                )
                return try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudStateRouterPayload.self, from: raw)
            }
            return (
                action: OfferDecisionActionKind.fromModelOutput(payload.action),
                targetAlias: payload.targetAlias ?? "",
                messageType: payload.messageType ?? "other_noise",
                confidence: payload.confidence ?? 0.85,
                reason: payload.reason ?? ""
            )
        }
    }

    // MARK: - Stage B Narrow Extractors (Merge Delta & Progress Snapshot)

    private static func extractMergeDelta(
        input: DealAnalysisInput,
        target: ActiveDealContextCard,
        facts: GroundedMessageFacts,
        fallbackOffer: DealAnalysisResult,
        settings: AppSettings,
        activeMode: AIEngineMode,
        cloudBackend: CloudAPIBackend
    ) async -> OfferMergeDelta {
        let userPrompt = """
        已有目标记录（\(target.alias)）：
        \(target.promptLine)

        新消息：
        \(input.text)
        \(facts.ocrWithQR.isEmpty ? "" : "\nOCR/二维码：\n\(facts.ocrWithQR)")
        """

        var updatedSummary: String?
        var extraConditions: [String] = []
        var extendedExpire: Date?
        var note = fallbackOffer.reason

        if activeMode == .cloudAPI {
            let apiKey = cloudBackend.transport.resolveAPIKey(for: settings)
            if !apiKey.isEmpty || (settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
                let sys = "\(mergeDeltaInstructions)\n严格只返回合法 JSON。"
                if let raw = try? await cloudBackend.transport.invoke(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: sys,
                    userText: userPrompt,
                    imageURLs: [],
                    maxTokens: 256,
                    schemaName: "merge_delta",
                    jsonSchema: CloudJSONSchemaSpec.mergeDelta(),
                    allowThinking: false
                ),
                   let payload = try? CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudMergeDeltaPayload.self, from: raw) {
                    if let s = payload.updatedBenefitSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                        updatedSummary = s
                    }
                    extraConditions = (payload.additionalConditions ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if let expRaw = payload.extendedExpireTime, !expRaw.isEmpty {
                        extendedExpire = OfferTemporalParser.parseDateString(expRaw, role: .expire)
                    }
                    if let n = payload.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                        note = n
                    }
                }
            }
        } else {
            let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            if model.isAvailable {
                let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)
                if let parsed: AFMMergeDelta = try? await AppleOnDeviceBackend.executeWithGuardrailFallback(
                    promptBody: userPrompt,
                    hasVisionAttachments: false,
                    attempt: { body, _, _ in
                        let session = LanguageModelSession(model: model, instructions: mergeDeltaInstructions)
                        return try await session.respond(to: body, generating: AFMMergeDelta.self, options: options).content
                    }
                ) {
                    let s = parsed.updatedBenefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { updatedSummary = s }
                    extraConditions = parsed.additionalConditions.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if !parsed.extendedExpireTime.isEmpty {
                        extendedExpire = OfferTemporalParser.parseDateString(parsed.extendedExpireTime, role: .expire)
                    }
                    if !parsed.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        note = parsed.note
                    }
                }
            }
        }

        return OfferMergeDelta(
            updatedBenefitSummary: updatedSummary ?? (fallbackOffer.benefitSummary.isEmpty ? nil : fallbackOffer.benefitSummary),
            additionalConditions: extraConditions.isEmpty ? fallbackOffer.conditions : extraConditions,
            extendedExpireTime: extendedExpire ?? fallbackOffer.expireTime,
            newActionEntries: fallbackOffer.actionEntries,
            note: note
        )
    }

    private static func extractProgressSnapshot(
        input: DealAnalysisInput,
        target: ActiveDealContextCard,
        ocrText: String,
        routerConfidence: Double,
        settings: AppSettings,
        backend: any AIInferenceBackend
    ) async throws -> OfferProgressSnapshot {
        let unit = target.progressUnit ?? .cny
        let targetHint = target.targetValue ?? 0
        let instructions = """
        你是一个信用卡/银行/航司活动进度解析助手。
        当前正在追踪的活动（\(target.alias)）：\(target.issuerName) · \(target.title)
        活动单位：\(unit.displayName)，已知目标值：\(targetHint > 0 ? unit.format(targetHint) : "未注明")。
        请准确提取：
        1. currentValue：当前已经累计完成的金额或笔数/航段（纯数字，严格保留小数如 12450.5 或 2，切勿四舍五入抹去小数；若原文只写了「还差/再消费」而未直接给出已累计数值请填 -1）。
        2. targetValue：页面或短信上显示的达标目标数值（纯数字；未出现填 -1）。
        3. isCompleted：是否已明确显示“已达标”“已完成”“可领奖”或当前已累计值 >= 目标值（若原文仍写「还差」「进行中」「继续消费可解锁」则必须填 false）。
        4. summaryNote：一句简洁中文总结。
        """

        var parts: [String] = []
        if !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("原文：\n\(input.text)")
        }
        if !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("截图 OCR：\n\(ocrText)")
        }
        let body = parts.isEmpty ? "请读取截图中的活动进度数值。" : parts.joined(separator: "\n\n")

        let rawRes = try await backend.analyzeProgress(
            instructions: instructions,
            promptBody: body,
            imageURLs: input.imageURLs,
            ocrText: ocrText,
            settings: settings
        )
        let resolvedTarget = rawRes.targetValue ?? (targetHint > 0 ? targetHint : nil)
        let res = OfferIntelligenceEngine.reconcileProgressArithmetic(
            parsed: rawRes,
            sourceText: "\(input.text)\n\(ocrText)",
            effectiveTarget: resolvedTarget
        )
        return OfferProgressSnapshot(
            kind: .checkpoint,
            currentValue: res.currentValue,
            signedDelta: nil,
            targetValue: res.targetValue,
            isCompleted: res.isCompleted,
            summaryNote: res.summaryNote,
            confidence: routerConfidence
        )
    }

    // MARK: - Topology B: Single-Pass Public Cloud API (1 HTTP RTT)

    private static func runSinglePassCloud(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        cloudBackend: CloudAPIBackend
    ) async throws -> OfferDecisionEnvelope {
        let apiKey = cloudBackend.transport.resolveAPIKey(for: settings)
        if apiKey.isEmpty {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key"
            ])
        }

        let staticSystemPrompt = """
        \(OfferPromptBuilder.buildStaticSystemInstructions(settings: settings, channelProfile: input.channelProfile))

        \(routerSystemInstructions(for: input.channelProfile))

        \(CloudJSONSchemaSpec.extractionFieldGuidance)
        - progressCurrentValue / progressDelta / progressTargetValue / progressIsCompleted / progressNote：仅当 action == "progress_update" 时填写，其余 action 填 null / false / 空字符串。
        - mergeNote：仅当 action == "merge_into" 时填写，其余填空字符串。

        严格只返回符合指定 Schema 的合法 JSON 对象，字符串值内不要出现英文双引号 "。
        """

        let baseUserBody = OfferPromptBuilder.buildCloudUserPromptBody(
            input: input,
            ocrText: facts.ocrWithQR,
            facts: facts
        )
        let activeBlock = formatActiveDealsContextBlock(activeDeals)
        let userPrompt = activeBlock.isEmpty ? baseUserBody : "\(baseUserBody)\n\n\(activeBlock)"

        let payload: CloudSinglePassDecisionPayload = try await cloudBackend.transport.invokeAndDecodeWithThinkingFallback(
            CloudSinglePassDecisionPayload.self,
            settings: settings,
            apiKey: apiKey,
            systemPrompt: staticSystemPrompt,
            userText: userPrompt,
            imageURLs: input.imageURLs,
            maxTokens: 1664,
            schemaName: "single_pass_decision",
            jsonSchema: CloudJSONSchemaSpec.singlePassDecision()
        )

        let providerLabel = "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"
        let action = OfferDecisionActionKind.fromModelOutput(payload.action)
        let byAlias = Dictionary(uniqueKeysWithValues: activeDeals.map { ($0.alias.uppercased(), $0) })
        let alias = (payload.targetAlias ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let conf = payload.confidence ?? 0.85

        func buildValidatedOffer(forceIsDeal: Bool) -> DealAnalysisResult {
            OfferValidationPipeline.finalizeResult(
                isDeal: forceIsDeal,
                offerKindRaw: payload.offerKind ?? "reward",
                recurrenceRaw: payload.recurrence ?? "one_time",
                recurrenceNote: payload.recurrenceNote ?? "",
                progressUnitRaw: payload.progressUnit ?? "checklist",
                targetValue: payload.targetValue ?? 0,
                tiersSummary: payload.tiersSummary ?? [],
                rewardDescription: payload.rewardDescription ?? "",
                payoutTiming: payload.payoutTiming ?? "",
                isCompletionNotice: payload.isCompletionNotice ?? (action == .completeAndReward),
                completedCampaignHint: payload.completedCampaignHint ?? "",
                confidence: conf,
                reason: payload.reason ?? "",
                domainRaw: payload.domain ?? "",
                issuerRaw: payload.issuerName ?? "",
                title: payload.title ?? "",
                benefitSummary: payload.benefitSummary ?? "",
                conditions: payload.conditions ?? [],
                startTimeRaw: payload.startTime ?? "",
                expireTimeRaw: payload.expireTime ?? "",
                rawTimeText: payload.rawTimeText ?? "",
                codes: payload.codesAndPassphrases ?? [],
                links: payload.links ?? [],
                participationGuide: payload.participationGuide ?? "",
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel,
                precomputedFacts: facts,
                policy: .forEngineMode(.cloudAPI)
            )
        }

        switch action {
        case .reject:
            return OfferDecisionEnvelope(
                decision: .reject(intent: payload.messageType ?? "other_noise", reason: payload.reason ?? "非目标优惠"),
                routingTier: .tier2Cloud,
                executionTopology: .singlePassCloud,
                confidence: conf,
                providerName: providerLabel
            )

        case .createNew:
            let offer = buildValidatedOffer(forceIsDeal: CloudAPIBackend.isActionableCloudVerdict(isDeal: payload.isDeal ?? true, messageType: payload.messageType))
            if !offer.isDeal {
                return OfferDecisionEnvelope(
                    decision: .reject(intent: payload.messageType ?? "other_noise", reason: offer.reason),
                    routingTier: .tier2Cloud,
                    executionTopology: .singlePassCloud,
                    confidence: offer.confidence,
                    providerName: providerLabel,
                    validationTrace: offer.validationTrace
                )
            }
            return OfferDecisionEnvelope(
                decision: .createNew(offer: offer),
                routingTier: .tier2Cloud,
                executionTopology: .singlePassCloud,
                confidence: offer.confidence,
                providerName: providerLabel,
                validationTrace: offer.validationTrace
            )

        case .mergeInto:
            let fallbackOffer = buildValidatedOffer(forceIsDeal: true)
            let targetID = byAlias[alias]?.dealID ?? UUID()
            let delta = OfferMergeDelta(
                updatedBenefitSummary: fallbackOffer.benefitSummary.isEmpty ? nil : fallbackOffer.benefitSummary,
                additionalConditions: fallbackOffer.conditions,
                extendedExpireTime: fallbackOffer.expireTime,
                newActionEntries: fallbackOffer.actionEntries,
                note: payload.mergeNote ?? payload.reason ?? ""
            )
            return OfferDecisionEnvelope(
                decision: .mergeInto(
                    targetDealID: targetID,
                    targetAlias: byAlias[alias]?.alias ?? alias,
                    delta: delta,
                    fallbackOffer: fallbackOffer
                ),
                routingTier: .tier2Cloud,
                executionTopology: .singlePassCloud,
                confidence: conf,
                providerName: providerLabel,
                validationTrace: fallbackOffer.validationTrace
            )

        case .progressUpdate:
            let targetCard = byAlias[alias]
            let targetID = targetCard?.dealID ?? UUID()
            let hasDelta = payload.progressDelta != nil && payload.progressCurrentValue == nil
            let rawProgress = ProgressUpdateResult(
                currentValue: payload.progressCurrentValue.flatMap { $0 >= 0 ? $0 : nil },
                targetValue: payload.progressTargetValue.flatMap { $0 > 0 ? $0 : nil },
                isCompleted: payload.progressIsCompleted ?? false,
                summaryNote: payload.progressNote ?? payload.reason ?? ""
            )
            let resolvedTarget = rawProgress.targetValue ?? targetCard?.targetValue
            let reconciled = hasDelta ? rawProgress : OfferIntelligenceEngine.reconcileProgressArithmetic(
                parsed: rawProgress,
                sourceText: "\(input.text)\n\(ocrText)",
                effectiveTarget: resolvedTarget
            )
            let snapshot = OfferProgressSnapshot(
                kind: hasDelta ? .delta : .checkpoint,
                currentValue: reconciled.currentValue,
                signedDelta: payload.progressDelta,
                targetValue: reconciled.targetValue,
                isCompleted: reconciled.isCompleted,
                summaryNote: reconciled.summaryNote,
                confidence: conf
            )
            return OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: targetID,
                    targetAlias: targetCard?.alias ?? alias,
                    snapshot: snapshot
                ),
                routingTier: .tier2Cloud,
                executionTopology: .singlePassCloud,
                confidence: conf,
                providerName: providerLabel
            )

        case .completeAndReward:
            let targetID = byAlias[alias]?.dealID ?? UUID()
            let candidateReward = buildValidatedOffer(forceIsDeal: true)
            let hasRewardPayload = candidateReward.isDeal && (!candidateReward.actionEntries.isEmpty || !candidateReward.title.isEmpty)
            return OfferDecisionEnvelope(
                decision: .completeAndReward(
                    targetDealID: targetID,
                    targetAlias: byAlias[alias]?.alias ?? alias,
                    completionNote: payload.reason ?? candidateReward.benefitSummary,
                    newReward: hasRewardPayload ? candidateReward : nil
                ),
                routingTier: .tier2Cloud,
                executionTopology: .singlePassCloud,
                confidence: conf,
                providerName: providerLabel,
                validationTrace: candidateReward.validationTrace
            )
        }
    }

    internal static func containsExplicitCampaignProgressCue(in text: String) -> Bool {
        text.range(
            of: #"(?:累计消费|已累计|当前进度|已完成\s*\d+|已达标|距(?:离)?达标|还差\s*\d+|档位|挑战赛|月月刷|周周刷)"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsLiveProgressBroadcastCue(in text: String) -> Bool {
        text.range(
            of: #"(?:已累计|当前进度|进度播报|进度提醒|进度更新|已完成\s*\d+|还差\s*\d+|再(?:消费|刷|飞|乘机)\s*\d+|距(?:离)?[^\n]{0,14}达标[^\n]{0,8}还差)"#,
            options: .regularExpression
        ) != nil
    }

    /// Identifies an unambiguous same-issuer, same-period supplement merge target when an incoming
    /// message explicitly supplements an existing active deal (e.g. adding a direct link or extension).
    private static func findDeterministicSupplementMergeTarget(
        for verified: DealAnalysisResult,
        sourceText: String,
        receivedAt: Date,
        activeDeals: [ActiveDealContextCard]
    ) -> ActiveDealContextCard? {
        let supplementCue = #"(?:补充|直达(?:报名)?链接|直达入口|发出来了|延长至|延期至|温馨补充)"#
        guard sourceText.range(of: supplementCue, options: .regularExpression) != nil else { return nil }
        let verifiedIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: verified.issuerName)?.canonicalName ?? verified.issuerName
        guard !verifiedIssuer.isEmpty else { return nil }

        let sameIssuerCandidates = activeDeals.filter { card in
            let cardIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: card.issuerName)?.canonicalName ?? card.issuerName
            guard cardIssuer == verifiedIssuer else { return false }
            if card.offerKind == .campaign,
               StateTransitionGuardStage.detectPeriodConflict(
                   sourceText: sourceText,
                   receivedAt: receivedAt,
                   targetPeriodKey: card.periodKey
               ) != nil {
                return false
            }
            return true
        }
        guard !sameIssuerCandidates.isEmpty else { return nil }
        if sameIssuerCandidates.count == 1 { return sameIssuerCandidates[0] }

        // Disambiguate among multiple same-issuer active deals using offerKind + character bigram overlap.
        func bigrams(_ s: String) -> Set<String> {
            let chars = Array(s.lowercased().filter { !$0.isWhitespace })
            guard chars.count >= 2 else { return [] }
            return Set((0..<(chars.count - 1)).map { String([chars[$0], chars[$0 + 1]]) })
        }
        let probeBigrams = bigrams("\(verified.title)\(verified.benefitSummary)\(sourceText)")
        return sameIssuerCandidates.max { lhs, rhs in
            let lScore = Double(probeBigrams.intersection(bigrams("\(lhs.title)\(lhs.benefitSummary)")).count)
                + (lhs.offerKind == verified.offerKind ? 3.0 : 0.0)
            let rScore = Double(probeBigrams.intersection(bigrams("\(rhs.title)\(rhs.benefitSummary)")).count)
                + (rhs.offerKind == verified.offerKind ? 3.0 : 0.0)
            return lScore < rScore
        }
    }
}
