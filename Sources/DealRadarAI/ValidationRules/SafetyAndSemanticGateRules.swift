import Foundation

/// Stage 2: Permanent safety & privacy invariants (anti-phishing, pure-transaction privacy guard,
/// anonymous/telecom/group issuer block, ultra-short fragment guard, low-confidence & domain scope gates)
/// plus policy-gated semantic rejection patches.
struct SafetyAndSemanticGateStageRule: OfferValidationRule {
    let stage: OfferValidationStage = .safetyAndSemanticGate

    func apply(to context: inout OfferValidationContext) {
        guard context.isDeal else { return }

        // 1. Hard safety invariant: reject anonymous / group-name / transit-card issuers.
        let stillIsWeChatGroupName: Bool = {
            guard context.isWeChatGroupNameIssuer,
                  IssuerRegistry.matchKnownIssuer(rawIssuer: context.issuerName) == nil else {
                return false
            }
            let senderTrim = context.input.sender.trimmingCharacters(in: .whitespacesAndNewlines)
            let issuerTrim = context.issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !issuerTrim.isEmpty && (senderTrim.localizedCaseInsensitiveContains(issuerTrim) || issuerTrim.localizedCaseInsensitiveContains(senderTrim))
        }()
        if OfferGuardPredicates.isGenericOrSuspiciousIssuer(context.issuerName)
            || stillIsWeChatGroupName
            || IssuerRegistry.isTransitCardChannel(context.issuerName) {
            context.reject(
                ruleID: "safety.generic_or_suspicious_issuer",
                stage: stage,
                reason: "缺少明确的目标出资机构署名（已拦截群名/交通卡/匿名占位符）"
            )
            return
        }

        // 2. Hard safety invariant: reject telecom carrier promos.
        if IssuerRegistry.isTelecomCarrier(context.issuerName) {
            context.reject(
                ruleID: "safety.telecom_carrier",
                stage: stage,
                reason: "运营商流量/漫游推广不属于银行、卡组织、支付平台或航司优惠"
            )
            return
        }

        // 3. Hard safety invariant: anti-phishing / ungrounded pure-text institution hallucination block.
        let cleanTitleForGuard = context.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if context.input.imageURLs.isEmpty
            && !context.looksLikeBareHostOrAbbrev
            && OfferGuardPredicates.isUngroundedIssuerHallucination(
                issuer: context.issuerName,
                hints: context.groundingHints,
                sourceWithSender: context.sourceWithSender
            ) {
            context.reject(
                ruleID: "safety.ungrounded_issuer_hallucination",
                stage: stage,
                reason: "原文与发件号均未出现「\(context.issuerName)」署名，已拦截疑似匿名或钓鱼短信"
            )
            return
        }

        let combinedSourceForGuard = "\(context.input.text)\n\(context.ocrText)"

        // 4. Hard privacy invariant: reject pure settled transaction/balance/credit-limit alerts.
        if context.ocrText.isEmpty && context.facts.isPureTransaction {
            context.reject(
                ruleID: "safety.pure_transaction_guard",
                stage: stage,
                reason: "普通消费/交易变动提醒，无优惠或活动信息"
            )
            return
        }

        // 5. Hard invariant: reject pure enrollment confirmation receipts (no links/codes/progress/reward terms).
        if OfferGuardPredicates.isPureEnrollmentReceipt(in: combinedSourceForGuard) {
            context.reject(
                ruleID: "safety.pure_enrollment_receipt",
                stage: stage,
                reason: "单纯报名/登记成功回执，不含新优惠条款、链接、券码或进度数值"
            )
            return
        }

        // 7. Policy-gated semantic patch (edge-3B-only in recommended tier): routine points-burn promos.
        if context.policy.isEnabled(.routinePointsBurnReject)
            && OfferGuardPredicates.isRoutinePointsBurnPromo(sourceText: combinedSourceForGuard) {
            context.reject(
                ruleID: PostValidationRuleGroup.routinePointsBurnReject.rawValue,
                stage: stage,
                reason: "常规消耗自有积分抵现或兑换普通商品，无额外净增量补贴"
            )
            return
        }

        // 8. Policy-gated semantic patch (channel-scoped): gray-market cashout/scalper & social-boost spam.
        if context.input.channelProfile.enablesGroupChatterAndSpamRules
            && context.policy.isEnabled(.grayMarketSocialSpamReject)
            && OfferGuardPredicates.isGrayMarketOrSocialSpam(title: cleanTitleForGuard, sourceText: combinedSourceForGuard) {
            context.reject(
                ruleID: PostValidationRuleGroup.grayMarketSocialSpamReject.rawValue,
                stage: stage,
                reason: "灰产收单/黄牛代操或好友助力拉人头骚扰消息，非官方真实优惠"
            )
            return
        }

        // 9. Hard safety invariant: ultra-short pure-text fragment guard.
        if context.input.imageURLs.isEmpty
            && context.ocrText.isEmpty
            && context.groundingHints.extractedURLs.isEmpty
            && OfferGuardPredicates.isUltraShortTextWithoutOfferDetail(context.input.text) {
            context.reject(
                ruleID: "safety.ultra_short_fragment",
                stage: stage,
                reason: "原文内容过短且无具体优惠金额、链接或图片，已拦截疑似碎片或模型幻觉"
            )
            return
        }

        // 10. Hard safety invariant: ultra-low confidence block.
        if context.clampedConfidence < 0.35 {
            context.reject(
                ruleID: "safety.low_confidence",
                stage: stage,
                reason: "AI 置信度过低（\(Int((context.clampedConfidence * 100).rounded()))%），已拦截疑似误判"
            )
            return
        }

        // 11. User-configured domain scope filter.
        if !context.settings.enabledDomains.contains(context.domain) {
            context.reject(
                ruleID: "safety.disabled_domain_scope",
                stage: stage,
                reason: "所属类别「\(context.domain.displayName)」当前未开启关注"
            )
        }
    }
}
