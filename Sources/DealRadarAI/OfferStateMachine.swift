import Foundation
import FoundationModels

/// Unified Active-Deal RAG State Machine orchestrating RTT-adaptive inference:
/// - **Local / Edge (Apple 3B, Local/LAN oMLX):** Stage A `StateRouter` (~60 tok) → Stage B narrow `TypedActionExtractor`
///   (zero extraction tokens on `.reject`).
/// - **Public Cloud APIs (Anthropic / OpenAI / Gemini):** Single-pass decision + payload in 1 HTTP roundtrip.
/// Every emitted decision passes through Stage 6 `StateTransitionGuardStage` before touching SQLite.
public enum OfferStateMachine {
    static let routerSystemInstructions = """
    你是 DealRadar 银行/卡组织/支付平台/航司优惠状态机路由器。请结合新消息与 `<active_deals>` 中已有记录（短编号 D1..D4），严格五选一输出动作 `action`：

    1. `create_new`：目标机构（银行/卡组织/支付平台/航司）的新优惠券、新立减、新消费达标活动，且与 `<active_deals>` 中记录不属于同一活动（不同机构、不同月份周期如2027年1月 vs 2026-12、或新发来的不同兑换码券，均必须选 `create_new`）。
    2. `merge_into`：与 `<active_deals>` 中某条 `D1..D4` 是**同一机构、同一周期、同一活动主题**，只是补充了直达链接/入口、延期截止时间或补充细则（只要同机构同周期同主题，选 `merge_into` 并填对应 `D1..D4`；若兑换码不同、机构不同或月份不同则选 `create_new`）。
    3. `progress_update`：播报 `<active_deals>` 中某条活动 `D1..D4` 当前的累计进度（如「已累计消费12500元，还差7500元」「已完成4笔，再消费2笔达标」「已完成2次有效乘机，再飞1次获赠」）。凡是原文仍写「还差/再消费/再飞」尚未达标，必须选 `progress_update`，绝不选 `complete_and_reward`。
    4. `complete_and_reward`：明确宣布 `<active_deals>` 中某条活动 `D1..D4` 已全部达标/已完成/奖励已解锁并提醒领取或附带兑换码。注意：「您已成功报名某活动」只是报名回执，必须选 `reject`，绝不是 `complete_and_reward`。
    5. `reject`：普通消费扣款/余额提醒、验证码、办卡/升级白金卡/提额/分期广告、单纯「报名成功」回执、已自动入账无需操作、保险理财广告、或无优惠群聊。

    【硬性约束】
    - 仅当 `action` 为 `merge_into` / `progress_update` / `complete_and_reward` 时填写 `targetAlias`（`D1`..`D4`）；`create_new` 和 `reject` 必须留空 `""`。
    - 严禁跨机构引用（例如工商银行消息绝不能引用招商银行的 D1）。
    """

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

        // Tier 0 (<1ms, 0 tokens): pure transaction/balance alerts without progress cues reject immediately.
        if input.imageURLs.isEmpty
            && facts.isPureTransaction
            && !containsExplicitCampaignProgressCue(in: input.text) {
            return OfferDecisionEnvelope(
                decision: .reject(intent: "other_noise", reason: "普通消费/交易变动提醒，无优惠或活动信息"),
                routingTier: .tier0Deterministic,
                executionTopology: topology,
                confidence: 0.99,
                providerName: "Tier-0 Deterministic Guard"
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

        // Fast path: when there are NO active deals retrieved, skip StateRouter and run single extraction directly!
        if activeDeals.isEmpty {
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
                    decision: .reject(intent: "other_noise", reason: analyzed.reason),
                    routingTier: tier,
                    executionTopology: .twoStageLocal,
                    confidence: analyzed.confidence,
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
            let snapshot = try await extractProgressSnapshot(
                input: input,
                target: targetCard,
                ocrText: ocrText,
                routerConfidence: routerVerdict.confidence,
                settings: settings,
                backend: backend
            )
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
                let session = LanguageModelSession(model: model, instructions: routerSystemInstructions)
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
            \(routerSystemInstructions)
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
                    jsonSchema: CloudJSONSchemaSpec.stateRouter()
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
                    jsonSchema: CloudJSONSchemaSpec.mergeDelta()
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
        1. currentValue：当前已经累计完成的金额/笔数/航段（纯数字，如 12450 或 3；若原文只写了「还差 X」而已知总目标 Y，请算为 Y - X；未明确出现填 -1）。
        2. targetValue：页面或短信上显示的达标目标数值（纯数字；未出现填 -1）。
        3. isCompleted：是否已明确显示“已达标”“已完成”“可领奖”或当前值 >= 目标值。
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

        let res = try await backend.analyzeProgress(
            instructions: instructions,
            promptBody: body,
            imageURLs: input.imageURLs,
            ocrText: ocrText,
            settings: settings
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
        \(OfferPromptBuilder.buildStaticSystemInstructions(settings: settings))

        \(routerSystemInstructions)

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

        let payload: CloudSinglePassDecisionPayload = try await CloudJSONUtilities.withRetry(maxAttempts: 3) {
            let raw = try await cloudBackend.transport.invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: userPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1664,
                schemaName: "single_pass_decision",
                jsonSchema: CloudJSONSchemaSpec.singlePassDecision()
            )
            return try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudSinglePassDecisionPayload.self, from: raw)
        }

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
            let targetID = byAlias[alias]?.dealID ?? UUID()
            let hasDelta = payload.progressDelta != nil && payload.progressCurrentValue == nil
            let snapshot = OfferProgressSnapshot(
                kind: hasDelta ? .delta : .checkpoint,
                currentValue: payload.progressCurrentValue.flatMap { $0 >= 0 ? $0 : nil },
                signedDelta: payload.progressDelta,
                targetValue: payload.progressTargetValue.flatMap { $0 > 0 ? $0 : nil },
                isCompleted: payload.progressIsCompleted ?? false,
                summaryNote: payload.progressNote ?? payload.reason ?? "",
                confidence: conf
            )
            return OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: targetID,
                    targetAlias: byAlias[alias]?.alias ?? alias,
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

    private static func containsExplicitCampaignProgressCue(in text: String) -> Bool {
        text.range(
            of: #"(?:累计消费|已累计|当前进度|已完成\s*\d+|已达标|距(?:离)?达标|还差\s*\d+|档位|挑战赛|月月刷|周周刷)"#,
            options: .regularExpression
        ) != nil
    }
}
