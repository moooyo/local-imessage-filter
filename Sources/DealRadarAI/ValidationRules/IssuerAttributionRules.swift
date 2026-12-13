import Foundation

/// Stage 1: Canonical issuer alignment, shortcode/official-URL recovery, payment-to-bank promotion,
/// and co-branded card-network-to-bank attribution.
struct IssuerAttributionStageRule: OfferValidationRule {
    let stage: OfferValidationStage = .issuerAttribution

    func apply(to context: inout OfferValidationContext) {
        if context.policy.isEnabled(.issuerCanonicalOverride) {
            if let grounded = OfferGuardPredicates.groundedCanonicalIssuer(
                hints: context.groundingHints,
                sourceWithSender: context.sourceWithSender,
                currentIssuer: context.issuerName,
                currentDomain: context.domain
            ) {
                if grounded.issuerName != context.issuerName || grounded.domain != context.domain {
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.issuerCanonicalOverride.rawValue,
                        stage: stage,
                        action: .overrodeField,
                        field: "issuerName",
                        before: context.issuerName,
                        after: grounded.issuerName,
                        note: "Grounded canonical issuer from sender shortcode / official URL"
                    )
                    context.issuerName = grounded.issuerName
                    context.domain = grounded.domain
                }
            }

            if context.domain == .cardNetwork,
               let groundedNetwork = OfferGuardPredicates.groundedCardNetworkIssuer(
                   in: context.sourceWithSender,
                   currentIssuer: context.issuerName
               ),
               groundedNetwork != context.issuerName {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.issuerCanonicalOverride.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "issuerName",
                    before: context.issuerName,
                    after: groundedNetwork,
                    note: "Corrected card-network misattribution from source text"
                )
                context.issuerName = groundedNetwork
            }
        }

        // Compute suspicious-issuer flags reused by Stage 1 recovery and Stage 2 hard safety gate.
        let looksLikeBareHostOrAbbrev = (context.issuerName.contains(".") || context.issuerName.lowercased() == "cup")
            && !context.issuerName.contains("银行") && !context.issuerName.contains("航空")
        let isWeChatGroupNameIssuer: Bool = {
            guard context.input.sourceKind == .wechat,
                  let msgID = context.input.sourceMessageID, msgID.contains("@chatroom") else {
                return false
            }
            let senderTrim = context.input.sender.trimmingCharacters(in: .whitespacesAndNewlines)
            let issuerTrim = context.issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard issuerTrim.count >= 2, !senderTrim.isEmpty else { return false }
            if IssuerRegistry.matchKnownIssuer(rawIssuer: issuerTrim) != nil { return false }
            return senderTrim.localizedCaseInsensitiveContains(issuerTrim)
                || issuerTrim.localizedCaseInsensitiveContains(senderTrim)
        }()
        context.looksLikeBareHostOrAbbrev = looksLikeBareHostOrAbbrev
        context.isWeChatGroupNameIssuer = isWeChatGroupNameIssuer

        let isTransitTargetIssuer = IssuerRegistry.isTransitCardChannel(context.issuerName)
        let needsIssuerRecovery = OfferGuardPredicates.isGenericOrSuspiciousIssuer(context.issuerName)
            || looksLikeBareHostOrAbbrev
            || isWeChatGroupNameIssuer
            || isTransitTargetIssuer
            || OfferGuardPredicates.isUngroundedIssuerHallucination(
                issuer: context.issuerName,
                hints: context.groundingHints,
                sourceWithSender: context.sourceWithSender
            )

        if context.policy.isEnabled(.issuerCanonicalOverride)
            && context.isDeal
            && needsIssuerRecovery
            && context.rawConfidence >= 0.35,
           let recovered = IssuerRegistry.findFirstKnownIssuer(in: "\(context.input.text)\n\(context.ocrText)")
                ?? IssuerRegistry.matchOfficialURLHost(in: context.sourceWithSender) {
            if recovered.canonicalName != context.issuerName || recovered.domain != context.domain {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.issuerCanonicalOverride.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "issuerName",
                    before: context.issuerName,
                    after: recovered.canonicalName,
                    note: "Recovered known issuer from source text / official URL host"
                )
                context.issuerName = recovered.canonicalName
                context.domain = recovered.domain
            }
        }

        // Promote bank-funded offers paid via payment channels to their funding bank, and normalize AlipayHK.
        if context.policy.isEnabled(.paymentToBankPromotion) && context.isDeal && context.domain == .payment {
            let metaCombined = "\(context.title)\n\(context.benefitSummary)\n\(context.input.text)"
            if context.issuerName == "支付宝",
               metaCombined.range(of: #"(?i)alipay\s*hk|alipay\+|港版支付宝|支付宝香港"#, options: .regularExpression) != nil {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.paymentToBankPromotion.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "issuerName",
                    before: context.issuerName,
                    after: "AlipayHK",
                    note: "Normalized Hong Kong Alipay offer to AlipayHK"
                )
                context.issuerName = "AlipayHK"
                context.domain = .payment
            }

            let bankExclusiveCues = "\(context.title)\n\(context.benefitSummary)\n\(context.ocrText)".range(
                of: #"(刷卡金|信用卡|借记卡|储蓄卡|资产提升|升金有礼|日均资产|金融资产|掌银|买单吧|缤纷生活|e生活)"#,
                options: .regularExpression
            ) != nil
            let promotedBankOrNetwork: CanonicalIssuer? = {
                if let inTitle = IssuerRegistry.findFirstKnownIssuer(in: context.title),
                   inTitle.domain == .bank || inTitle.domain == .cardNetwork {
                    return inTitle
                }
                if let inBenefit = IssuerRegistry.findFirstKnownIssuer(in: context.benefitSummary),
                   inBenefit.domain == .bank || inBenefit.domain == .cardNetwork {
                    return inBenefit
                }
                if let byURL = IssuerRegistry.matchOfficialURLHost(in: context.sourceWithSender),
                   byURL.domain == .bank || byURL.domain == .cardNetwork {
                    return byURL
                }
                if bankExclusiveCues,
                   let inBody = IssuerRegistry.findFirstKnownIssuer(in: "\(context.input.text)\n\(context.ocrText)"),
                   inBody.domain == .bank || inBody.domain == .cardNetwork {
                    return inBody
                }
                return nil
            }()
            if let promoted = promotedBankOrNetwork {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.paymentToBankPromotion.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "issuerName",
                    before: context.issuerName,
                    after: promoted.canonicalName,
                    note: "Promoted bank-funded payment-channel offer to funding bank"
                )
                context.issuerName = promoted.canonicalName
                context.domain = promoted.domain
            } else if bankExclusiveCues {
                let isStrictlyBankProduct = "\(context.title)\n\(context.benefitSummary)\n\(context.ocrText)".range(
                    of: #"(刷卡金|资产提升|升金有礼|日均资产|信用卡消费排名|消费排名竞赛)"#,
                    options: .regularExpression
                ) != nil
                if isStrictlyBankProduct {
                    context.reject(
                        ruleID: PostValidationRuleGroup.paymentToBankPromotion.rawValue,
                        stage: stage,
                        reason: "银行信用卡/资产提升活动缺少具体出资银行署名，不归类到支付渠道"
                    )
                }
            }
        }

        // Single-bank co-branded card attribution (opt-in heuristic; disabled in recommended production policies after ablation).
        if context.policy.isEnabled(.coBrandCardNetworkToBank)
            && context.isDeal
            && context.domain == .cardNetwork
            && context.groundingHints.senderIssuer?.domain != .cardNetwork {
            let fullBody = "\(context.title)\n\(context.benefitSummary)\n\(context.input.text)\n\(context.ocrText)"
            let isNetworkWideOffer = fullBody.range(
                of: #"(?:所有|任意|各大银行|各银行|各行|境内发行|全网|发行的\s*(?:银联|Visa|万事达|运通|JCB))"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            if !isNetworkWideOffer {
                let bankCardPattern = #"(?:平安|招行|招商|工行|工商|建行|建设|农行|农业|中行|中国银行|交行|交通|广发|兴业|中信|浦发|光大|民生|华夏|邮储|汇丰|渣打|花旗|恒生|东亚|宁波|北京|上海|南京|杭州|江苏)(?:银行)?[^\n，,。；;]{0,6}(?:车主卡|信用卡|白金卡|金卡|普卡|钻卡|世界卡|黑金卡|联名卡|借记卡|储蓄卡|卡)"#
                let promotedBank: CanonicalIssuer? = {
                    if let inTitle = IssuerRegistry.findFirstKnownIssuer(in: context.title), inTitle.domain == .bank {
                        return inTitle
                    }
                    if let inBenefit = IssuerRegistry.findFirstKnownIssuer(in: context.benefitSummary), inBenefit.domain == .bank {
                        return inBenefit
                    }
                    if let range = "\(context.input.text)\n\(context.ocrText)".range(of: bankCardPattern, options: .regularExpression),
                       let matched = IssuerRegistry.findFirstKnownIssuer(in: String("\(context.input.text)\n\(context.ocrText)"[range])),
                       matched.domain == .bank {
                        return matched
                    }
                    return nil
                }()
                if let promotedBank {
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.coBrandCardNetworkToBank.rawValue,
                        stage: stage,
                        action: .overrodeField,
                        field: "issuerName",
                        before: context.issuerName,
                        after: promotedBank.canonicalName,
                        note: "Promoted single-bank co-branded card offer from card network to issuing bank"
                    )
                    context.issuerName = promotedBank.canonicalName
                    context.domain = .bank
                }
            }
        }
    }
}
