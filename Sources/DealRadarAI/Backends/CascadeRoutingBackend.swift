import Foundation

/// Opt-in 3-tier cascading orchestrator (`Tier 0 Deterministic → Tier 1 Edge 3B → Tier 2 Local 35B / Cloud API`).
///
/// - **Tier 0 (<1ms, 0 tokens):** Deterministic pure-transaction guard short-circuits immediately.
/// - **Tier 1 (Apple On-Device 3B):** Handles ~80-85% of routine traffic completely offline.
/// - **Tier 2 (Local 35B oMLX / Cloud API):** Escalates ONLY when Tier 1 lands in gray confidence
///   (`0.35..<0.82`), flags `needsReview`, or encounters complex multi-region posters (`regions.count >= 2`
///   or long text `> 1200` chars). Logs disagreements between Tier 1 and Tier 2 for `DealRadarEval harvest`.
public final class CascadeRoutingBackend: OfferAIPipeline {
    public let tier1Pipeline: any OfferAIPipeline
    public let tier2Pipeline: any OfferAIPipeline
    public let tier2SettingsOverride: AppSettings?
    public let confidenceEscalationFloor: Double
    public let confidenceEscalationCeiling: Double
    public let onDisagreement: (@Sendable (CascadeDisagreementRecord) -> Void)?

    public init(
        tier1Pipeline: any OfferAIPipeline,
        tier2Pipeline: any OfferAIPipeline,
        tier2SettingsOverride: AppSettings? = nil,
        confidenceEscalationFloor: Double = 0.35,
        confidenceEscalationCeiling: Double = 0.82,
        onDisagreement: (@Sendable (CascadeDisagreementRecord) -> Void)? = nil
    ) {
        self.tier1Pipeline = tier1Pipeline
        self.tier2Pipeline = tier2Pipeline
        self.tier2SettingsOverride = tier2SettingsOverride
        self.confidenceEscalationCeiling = confidenceEscalationCeiling
        self.confidenceEscalationFloor = confidenceEscalationFloor
        self.onDisagreement = onDisagreement
    }

    public func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        tier1Pipeline.checkAppleAIAvailability()
    }

    public func isApplePCCAvailable() -> Bool {
        tier1Pipeline.isApplePCCAvailable()
    }

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        try await tier2Pipeline.testCloudConnection(settings: tier2SettingsOverride ?? settings, apiKey: apiKey)
    }

    public func fetchAvailableCloudModels(baseURL: String, apiKey: String) async throws -> [String] {
        try await tier2Pipeline.fetchAvailableCloudModels(baseURL: baseURL, apiKey: apiKey)
    }

    public func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) {
        await tier1Pipeline.extractOCRAndQRCodes(from: imageURLs)
    }

    public func analyzePosterImages(from imageURLs: [URL]) async -> [AnalyzedPosterImage] {
        await tier1Pipeline.analyzePosterImages(from: imageURLs)
    }

    public func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        recallExamples: [UserFeedbackExample]
    ) async -> TriageChunkOutcome {
        await triageChunk(
            items: items,
            settings: settings,
            overrideMode: overrideMode,
            recallExamples: recallExamples,
            channelProfile: .manual
        )
    }

    public func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        recallExamples: [UserFeedbackExample],
        channelProfile: ChannelProfile
    ) async -> TriageChunkOutcome {
        await tier1Pipeline.triageChunk(
            items: items,
            settings: settings,
            overrideMode: overrideMode ?? .appleOnDevice,
            recallExamples: recallExamples,
            channelProfile: channelProfile
        )
    }

    public func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        skipStage1Triage: Bool,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> DealAnalysisResult {
        if let overrideMode {
            let target = (overrideMode == .appleOnDevice) ? tier1Pipeline : tier2Pipeline
            return try await target.analyze(
                input: input,
                settings: settings,
                overrideMode: overrideMode,
                skipStage1Triage: skipStage1Triage,
                precomputedOCR: precomputedOCR
            )
        }

        // Tier 0 deterministic pure-transaction short-circuit (<1ms, 0 tokens).
        if input.channelProfile.enablesPureTransactionShortCircuit
            && input.imageURLs.isEmpty
            && OfferGuardPredicates.isPureTransactionNotification(sender: input.sender, text: input.text) {
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: 0.99,
                reason: "普通消费/交易变动提醒，无优惠或活动信息",
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                providerName: "Tier-0 Deterministic Guard"
            )
        }

        // Complex multi-region posters escalate directly to Tier 2.
        if directTier2EscalationReason(input: input) != nil {
            let t2Settings = tier2SettingsOverride ?? settings
            return try await tier2Pipeline.analyze(
                input: input,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                skipStage1Triage: true,
                precomputedOCR: precomputedOCR
            )
        }

        // Tier 1 (Apple On-Device 3B)
        let tier1Result = try await tier1Pipeline.analyze(
            input: input,
            settings: settings,
            overrideMode: .appleOnDevice,
            skipStage1Triage: skipStage1Triage,
            precomputedOCR: precomputedOCR
        )

        if let reason = postTier1EscalationReason(confidence: tier1Result.confidence, needsReview: tier1Result.needsReview) {
            let t2Settings = tier2SettingsOverride ?? settings
            if let tier2Result = try? await tier2Pipeline.analyze(
                input: input,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                skipStage1Triage: true,
                precomputedOCR: precomputedOCR
            ) {
                if tier1Result.isDeal != tier2Result.isDeal || tier1Result.offerKind != tier2Result.offerKind {
                    onDisagreement?(CascadeDisagreementRecord(
                        sourceSnippet: String(input.text.prefix(160)),
                        tier1Action: tier1Result.isDeal ? .createNew : .reject,
                        tier1Confidence: tier1Result.confidence,
                        tier2Action: tier2Result.isDeal ? .createNew : .reject,
                        tier2Confidence: tier2Result.confidence,
                        escalationReason: reason
                    ))
                }
                return tier2Result
            }
        }
        return tier1Result
    }

    public func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> OfferDecisionEnvelope {
        if let overrideMode {
            let target = (overrideMode == .appleOnDevice) ? tier1Pipeline : tier2Pipeline
            return try await target.decide(
                input: input,
                activeDeals: activeDeals,
                settings: settings,
                overrideMode: overrideMode,
                precomputedOCR: precomputedOCR
            )
        }

        // Tier 0 deterministic pure-transaction short-circuit (<1ms, 0 tokens), preserving explicit progress cues.
        if input.channelProfile.enablesPureTransactionShortCircuit
            && input.imageURLs.isEmpty
            && OfferGuardPredicates.isPureTransactionNotification(sender: input.sender, text: input.text)
            && !OfferStateMachine.containsExplicitCampaignProgressCue(in: input.text) {
            return OfferDecisionEnvelope(
                decision: .reject(intent: "other_noise", reason: "普通消费/交易变动提醒，无优惠或活动信息"),
                routingTier: .tier0Deterministic,
                executionTopology: .twoStageLocal,
                confidence: 0.99,
                providerName: "Tier-0 Deterministic Guard"
            )
        }

        if directTier2EscalationReason(input: input) != nil {
            let t2Settings = tier2SettingsOverride ?? settings
            var t2Env = try await tier2Pipeline.decide(
                input: input,
                activeDeals: activeDeals,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                precomputedOCR: precomputedOCR
            )
            t2Env.routingTier = .tier2Cloud
            return t2Env
        }

        var tier1Env = try await tier1Pipeline.decide(
            input: input,
            activeDeals: activeDeals,
            settings: settings,
            overrideMode: .appleOnDevice,
            precomputedOCR: precomputedOCR
        )
        tier1Env.routingTier = .tier1Edge

        let tier1NeedsReview: Bool = {
            switch tier1Env.decision {
            case .createNew(let offer): return offer.needsReview
            case .mergeInto(_, _, _, let fallback): return fallback.needsReview
            case .progressUpdate(_, _, let snap): return snap.requiresConfirmation
            case .completeAndReward(_, _, _, let reward): return reward?.needsReview ?? false
            case .reject: return false
            }
        }()

        let escalationReason: String? = {
            if let base = postTier1EscalationReason(confidence: tier1Env.confidence, needsReview: tier1NeedsReview) {
                return base
            }
            if let downgraded = tier1Env.downgradedFromAction {
                return "tier1_guard_downgraded:\(downgraded.rawValue)"
            }
            if !activeDeals.isEmpty && tier1Env.confidence < 0.88 {
                return "tier1_state_machine_active_deals_margin:\(String(format: "%.2f", tier1Env.confidence))"
            }
            return nil
        }()

        if let reason = escalationReason {
            let t2Settings = tier2SettingsOverride ?? settings
            if var tier2Env = try? await tier2Pipeline.decide(
                input: input,
                activeDeals: activeDeals,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                precomputedOCR: precomputedOCR
            ) {
                tier2Env.routingTier = .tier2Cloud
                if tier1Env.decision.actionKind != tier2Env.decision.actionKind
                    || tier1Env.decision.targetAlias != tier2Env.decision.targetAlias {
                    onDisagreement?(CascadeDisagreementRecord(
                        sourceSnippet: String(input.text.prefix(160)),
                        tier1Action: tier1Env.decision.actionKind,
                        tier1Confidence: tier1Env.confidence,
                        tier2Action: tier2Env.decision.actionKind,
                        tier2Confidence: tier2Env.confidence,
                        escalationReason: reason
                    ))
                }
                return tier2Env
            }
        }
        return tier1Env
    }

    public func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> [DealAnalysisResult] {
        if let overrideMode {
            let target = (overrideMode == .appleOnDevice) ? tier1Pipeline : tier2Pipeline
            return try await target.analyzeMultiple(
                input: input,
                settings: settings,
                overrideMode: overrideMode,
                precomputedOCR: precomputedOCR
            )
        }

        let isMultiCardOrComplex = directTier2EscalationReason(input: input) != nil
            || input.imageURLs.count >= 2
            || (input.document?.structuredCardCount ?? 0) >= 2
        if isMultiCardOrComplex {
            let t2Settings = tier2SettingsOverride ?? settings
            return try await tier2Pipeline.analyzeMultiple(
                input: input,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                precomputedOCR: precomputedOCR
            )
        }

        let tier1Results = try await tier1Pipeline.analyzeMultiple(
            input: input,
            settings: settings,
            overrideMode: .appleOnDevice,
            precomputedOCR: precomputedOCR
        )
        let shouldEscalate = tier1Results.contains { res in
            postTier1EscalationReason(confidence: res.confidence, needsReview: res.needsReview) != nil
        }
        if shouldEscalate {
            let t2Settings = tier2SettingsOverride ?? settings
            if let tier2Results = try? await tier2Pipeline.analyzeMultiple(
                input: input,
                settings: t2Settings,
                overrideMode: .cloudAPI,
                precomputedOCR: precomputedOCR
            ) {
                return tier2Results
            }
        }
        return tier1Results
    }

    public func judgeSameOffer(candidate: DealItem, existing: DealItem, settings: AppSettings) async -> Bool {
        await tier1Pipeline.judgeSameOffer(candidate: candidate, existing: existing, settings: settings)
    }

    public func analyzeProgressUpdate(
        campaign: DealItem,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        try await tier1Pipeline.analyzeProgressUpdate(campaign: campaign, text: text, imageURLs: imageURLs, settings: settings)
    }

    public func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String],
        imageURLs: [URL],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        await tier1Pipeline.analyzeMileageSnapshot(
            account: account,
            text: text,
            interceptedJSONBlobs: interceptedJSONBlobs,
            imageURLs: imageURLs,
            settings: settings
        )
    }

    public func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings,
        policy: PostValidationPolicy
    ) -> DealAnalysisResult {
        tier1Pipeline.replayFinalize(snapshot: snapshot, settings: settings, policy: policy)
    }

    // MARK: - Escalation Policy

    private func directTier2EscalationReason(input: DealAnalysisInput) -> String? {
        if let doc = input.document {
            let totalRegions = doc.analyzedImages.reduce(0) { $0 + $1.regions.count }
            if totalRegions >= 2 {
                return "complex_multi_region_poster(\(totalRegions))"
            }
        }
        if input.imageURLs.count >= 2 {
            return "multi_image_bundle(\(input.imageURLs.count))"
        }
        if input.text.count > 1200 {
            return "long_text(\(input.text.count))"
        }
        return nil
    }

    private func postTier1EscalationReason(confidence: Double, needsReview: Bool) -> String? {
        if needsReview {
            return "tier1_needs_review"
        }
        if confidence >= confidenceEscalationFloor && confidence < confidenceEscalationCeiling {
            return "tier1_gray_confidence(\(String(format: "%.2f", confidence)))"
        }
        return nil
    }
}
