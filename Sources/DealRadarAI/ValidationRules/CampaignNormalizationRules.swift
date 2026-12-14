import Foundation

/// Stage 5: Completion-notice cue guard, `campaign <-> reward` normalization, deterministic tier/target/recurrence/unit
/// backfill, payout timing extraction, enrollment lifecycle suggestion, and default transaction auto-match rules.
struct OfferKindAndCampaignStageRule: OfferValidationRule {
    let stage: OfferValidationStage = .offerKindAndCampaign

    func apply(to context: inout OfferValidationContext) {
        let combinedSource = context.combinedSource

        let effectiveIsCompletionNotice: Bool
        if context.policy.isEnabled(.completionNoticeCueGuard) {
            effectiveIsCompletionNotice = context.rawIsCompletionNotice && context.facts.hasExplicitCompletionNoticeCue
            if context.rawIsCompletionNotice && !effectiveIsCompletionNotice {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.completionNoticeCueGuard.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "isCompletionNotice",
                    before: "true",
                    after: "false",
                    note: "Suppressed false-positive isCompletionNotice lacking explicit completion cue"
                )
            }
        } else {
            effectiveIsCompletionNotice = context.rawIsCompletionNotice
        }
        context.effectiveIsCompletionNotice = effectiveIsCompletionNotice

        var resolvedOfferKind = OfferKind.fromModelOutput(context.offerKindRaw)
        let modelTiers = OfferCampaignParser.parseTiers(from: context.tiersSummary)
        let deterministicTiers = context.facts.deterministicTiers
        var parsedTiers: [CampaignTier] = {
            guard context.policy.isEnabled(.campaignFieldBackfill), deterministicTiers.count >= 2 else { return modelTiers }
            let modelTargets = modelTiers.compactMap { OfferCampaignParser.safeTargetKey($0.targetValue) }
            let detTargets = deterministicTiers.compactMap { OfferCampaignParser.safeTargetKey($0.targetValue) }
            if modelTargets.count != modelTiers.count || modelTargets != detTargets {
                return deterministicTiers
            }
            return zip(modelTiers, deterministicTiers).map { modelTier, detTier in
                let chosenReward = detTier.rewardDescription.count >= modelTier.rewardDescription.count
                    ? detTier.rewardDescription
                    : modelTier.rewardDescription
                return CampaignTier(targetValue: detTier.targetValue, rewardDescription: chosenReward)
            }
        }()

        let hasDirectRedeemCode = context.actionEntries.contains { $0.kind == .couponCode || $0.kind == .passphrase }
        if context.policy.isEnabled(.offerKindNormalization) && context.isDeal && resolvedOfferKind == .campaign {
            if OfferCampaignParser.shouldNormalizeCampaignToReward(
                sourceText: combinedSource,
                hasDirectRedeemCode: hasDirectRedeemCode,
                isCompletionNotice: effectiveIsCompletionNotice,
                targetValue: max(0, context.targetValue),
                tiersCount: parsedTiers.count
            ) {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.offerKindNormalization.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "offerKind",
                    before: "campaign",
                    after: "reward",
                    note: "Normalized one-shot/instant/redeemable offer from campaign to reward"
                )
                resolvedOfferKind = .reward
            }
        } else if context.policy.isEnabled(.offerKindNormalization)
            && context.isDeal
            && resolvedOfferKind == .reward
            && !hasDirectRedeemCode
            && !effectiveIsCompletionNotice
            && !context.facts.hasExplicitCompletionNoticeCue {
            let isSpendEnrollmentCampaign = combinedSource.contains("报名")
                && (combinedSource.contains("消费进阶") || combinedSource.contains("累计消费") || combinedSource.contains("消费达标") || combinedSource.contains("刷卡达标"))
            let isEnglishSpendEnrollmentCampaign = combinedSource.range(
                of: #"(?:\b(?:enroll|register)\b[^\n]{0,40}\bspend\b[^\n]{0,20}(?:\$|USD|US\$|¥|CNY|RMB)?\s*\d|\bspend\s+(?:at\s+least\s+)?(?:\$|USD|US\$|¥|CNY|RMB)\s*\d[\d,]*(?:\.\d+)?[^\n]{0,100}\b(?:statement\s+credit|cash\s*back|bonus\s+(?:points|miles)|credit)\b)"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            let isFlightOrMileageAccumulationCampaign = combinedSource.range(
                of: #"(?:(?:报名[^\n]{0,12})?(?:乘坐|搭乘|实飞|飞行)[^\n]{0,16}(?:满|达)\s*\d+\s*(?:次|个?航段|段)|飞满\s*\d+\s*(?:次|个?航段|段)|(?:刷卡|乘机|定级|消费)?累计[^\n]{0,8}(?:满|达)?\s*\d[\d,\.]*\s*(?:万|千)?\s*(?:公里|里程|积分|个?航段))"#,
                options: .regularExpression
            ) != nil
            let titleAndBenefit = "\(context.title) \(context.benefitSummary)"
            let looksLikeAlreadyEarnedOrInstant = titleAndBenefit.range(
                of: #"(已达标|已发放|已入账|已领取|已获得|待领取|领取提醒|即将过期|到期提醒|过期提醒|1分购|0元购|0\.01元|随机立减|随机减|即减|即減|直减)"#,
                options: .regularExpression
            ) != nil
            let progressTrackedText = "\(titleAndBenefit)\n\(combinedSource)"
            let hasInvitedSpendTask = combinedSource.range(of: #"(?:邀约|受邀)"#, options: .regularExpression) != nil
                && combinedSource.range(of: #"(?:消费|刷卡|支付)满\s*\d[\d,\.]*"#, options: .regularExpression) != nil
            let isFutureSpendOrTaskCampaign = !looksLikeAlreadyEarnedOrInstant && (
                parsedTiers.count >= 2
                || hasInvitedSpendTask
                || progressTrackedText.range(
                    of: #"(?:(?:消费|刷卡|支付|交易)达标|累计[^\n，,。；;]{0,8}(?:满|达)\s*\d[\d,\.]*|每[个]?[周月日]累计|每[个]?[周月日][^\n，,。；;]{0,16}(?:消费|刷卡|支付|满)\s*\d[\d,\.]*|每周[一二三四五六日天][^\n，,。；;]{0,16}满\s*\d[\d,\.]*|资产提升|升金有礼|消费排名)"#,
                    options: .regularExpression
                ) != nil
            )
            if isSpendEnrollmentCampaign || isEnglishSpendEnrollmentCampaign || isFlightOrMileageAccumulationCampaign || isFutureSpendOrTaskCampaign {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.offerKindNormalization.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "offerKind",
                    before: "reward",
                    after: "campaign",
                    note: "Promoted progress-tracked spend/enrollment/recurring task from reward to campaign"
                )
                resolvedOfferKind = .campaign
            }
        }
        context.offerKind = resolvedOfferKind

        guard context.isDeal && resolvedOfferKind == .campaign else {
            context.campaignDetails = nil
            context.suggestedCampaignLifecycle = .inProgress
            return
        }

        var recurrence = CampaignRecurrence.fromModelOutput(context.recurrenceRaw)
        let originalRecurrence = recurrence
        if context.policy.isEnabled(.campaignFieldBackfill) {
            let hasMonthlyCampaignPhrase = combinedSource.range(
                of: #"(?<![次当每上下本])月月(?![底末初])"#,
                options: .regularExpression
            ) != nil
            let hasExplicitRecurringCue = combinedSource.contains("每月")
                || combinedSource.contains("每个月")
                || hasMonthlyCampaignPhrase
                || combinedSource.contains("每周")
                || combinedSource.contains("每日")
                || combinedSource.contains("每天")
                || combinedSource.contains("每期")
            let hasSingleMonthCue = combinedSource.contains("本月")
                || combinedSource.contains("当月")
                || combinedSource.range(of: #"(?<!每)\d{1,2}月(?!底前.*每月)"#, options: .regularExpression) != nil
            if recurrence == .monthly && !hasExplicitRecurringCue && hasSingleMonthCue {
                recurrence = .oneTime
            } else if recurrence == .oneTime && hasExplicitRecurringCue {
                if combinedSource.range(of: #"(?:每月|每个月)(?!限\d|最高)"#, options: .regularExpression) != nil
                    || hasMonthlyCampaignPhrase {
                    recurrence = .monthly
                } else if combinedSource.range(of: #"每周[一二三四五六日天]?|每周(?!限\d|最高)"#, options: .regularExpression) != nil {
                    recurrence = .weekly
                } else if combinedSource.range(of: #"(?:每日|每天)(?!限\d|最高)"#, options: .regularExpression) != nil {
                    recurrence = .daily
                }
            }
            if recurrence != originalRecurrence {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.campaignFieldBackfill.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "recurrence",
                    before: originalRecurrence.rawValue,
                    after: recurrence.rawValue,
                    note: "Aligned campaign recurrence with explicit source periodicity cues"
                )
            }
        }

        var unit = ProgressUnit.fromModelOutput(context.progressUnitRaw)
        let cleanTarget = max(0, context.targetValue)
        let maxTierTarget = parsedTiers.map(\.targetValue).max() ?? 0
        var effectiveTarget = max(cleanTarget, maxTierTarget)
        let initialTarget = effectiveTarget
        let initialUnit = unit

        if context.policy.isEnabled(.campaignFieldBackfill) {
            if let fallback = context.facts.deterministicTarget {
                if effectiveTarget <= 0 {
                    effectiveTarget = fallback.targetValue
                    unit = fallback.unit
                } else {
                    if unit == .checklist || (fallback.unit == .usd && unit == .cny && abs(fallback.targetValue - effectiveTarget) < 1e-6) {
                        unit = fallback.unit
                    } else if fallback.unit == .count && (unit == .points || unit == .cny) && effectiveTarget > fallback.targetValue * 10 {
                        let rewardClausePattern = "(?:额外)?(?:赠送|赠|送|返|奖励|奖|获得|领|领取)\\s*\(Int(effectiveTarget))\\s*(?:[\\u4e00-\\u9fa5]{0,8})?(?:里程|积分|积点|分|公里)"
                        if combinedSource.range(of: rewardClausePattern, options: .regularExpression) != nil {
                            unit = .count
                            effectiveTarget = fallback.targetValue
                        }
                    } else if fallback.unit == .count && unit == .cny && effectiveTarget > 0 {
                        let perTxnMinPattern = "(?:每笔|单笔)(?:消费|刷卡|支付)?(?:满|达|≥|>=|不少于|不低于)?\\s*\(Int(effectiveTarget))\\s*(?:元|人民币|CNY|RMB)"
                        if combinedSource.range(of: perTxnMinPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                            unit = .count
                            effectiveTarget = fallback.targetValue
                        }
                    }
                    if fallback.unit == unit && fallback.targetValue > effectiveTarget {
                        if fallback.isMultiTierMax {
                            effectiveTarget = fallback.targetValue
                        } else if fallback.unit == .cny || fallback.unit == .usd {
                            let intTarget = Int(effectiveTarget)
                            let rewardConfusionPattern = "(?:返现|返|立减|减|赠送|赠|送|奖励|奖|回赠|最高|credit|cashback|bonus|receive\\s+(?:a\\s+)?)\\s*(?:\\$|USD\\s*|US\\$\\s*|HK\\$|HKD\\s*|¥|￥)?\\s*\(intTarget)(?:\\b|\\s*(?:元|港币|港元|港幣|人民币|CNY|RMB|HKD|USD|美元))"
                            let targetAppearsStandalone = combinedSource.range(
                                of: "(?<![\\d.,])\(intTarget)(?![\\d.,])",
                                options: .regularExpression
                            ) != nil
                            let isConfusedWithReward = combinedSource.range(
                                of: rewardConfusionPattern,
                                options: [.regularExpression, .caseInsensitive]
                            ) != nil
                            if isConfusedWithReward || !targetAppearsStandalone {
                                effectiveTarget = fallback.targetValue
                            }
                        }
                    }
                }
            }
            let isMilesOrPointsTarget = combinedSource.range(
                of: #"(累计|满|达|刷卡)\s*\d[\d,\.]*\s*(里程|积分|积点)"#,
                options: .regularExpression
            ) != nil
            let hasMoneySpendTarget = combinedSource.range(
                of: #"(累计|消费|单笔|实付|签账|簽賬)?\s*(满|滿|达|達)\s*(?:HK\$|HKD\s*)?\d[\d,\.]*\s*(万|萬|千)?\s*(元|港币|港元|港幣|HKD|美元|USD)?"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil && combinedSource.range(
                of: #"(?:满|滿|达|達)\s*(?:(?:HK\$|HKD\s*)\d|\d[\d,\.]*\s*(?:万|萬|千)?\s*(?:元|港币|港元|港幣|HKD|美元|USD))"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            if effectiveTarget > 0 && isMilesOrPointsTarget && !hasMoneySpendTarget {
                unit = .points
            }
            let hasExplicitCountTarget = combinedSource.range(
                of: #"(累计|消费|支付|交易|刷卡|满|达)\s*\d+\s*[笔次]"#,
                options: .regularExpression
            ) != nil
            if unit == .count && (effectiveTarget >= 200 || (hasMoneySpendTarget && !hasExplicitCountTarget)) {
                let isUSDSource = combinedSource.contains("USD") || combinedSource.contains("美元") || combinedSource.contains("$")
                unit = isUSDSource ? .usd : .cny
            }
            let hasSmallMoneyCue = combinedSource.range(of: #"(满|达|实付|消费)\s*[1-5](\.\d+)?\s*元|[1-5]元购"#, options: .regularExpression) != nil
            let hasActionCountCue = combinedSource.contains("查看账单")
                || combinedSource.contains("打卡")
                || combinedSource.contains("签到")
                || combinedSource.contains("登录")
                || combinedSource.range(of: #"\d+\s*[笔次]"#, options: .regularExpression) != nil
            if unit == .cny && effectiveTarget > 0 && effectiveTarget <= 5 && hasActionCountCue && !hasSmallMoneyCue {
                unit = .count
            }
            let hasOnlySingleMatchingTier = parsedTiers.count == 1
                && abs(parsedTiers[0].targetValue - effectiveTarget) < 1e-6
            if context.facts.deterministicTarget == nil
                && (parsedTiers.isEmpty || hasOnlySingleMatchingTier)
                && (unit == .cny || unit == .checklist)
                && effectiveTarget > 0
                && !hasMoneySpendTarget {
                let intTarget = Int(effectiveTarget)
                let rewardAmountPattern = "(?:最高|抽取|抽|立减|减|返现|返|赠送|赠|送|领取|领|获得|赢取|赢|享)\\s*\(intTarget)\\s*(?:元|人民币|CNY|RMB|港币|港元|HKD)"
                let hasAnySpendCue = combinedSource.range(
                    of: #"(?:消费|刷卡|支付|交易|单笔|累计|实付)\s*(?:满|达|≥|>=|不少于|不低于|超过)"#,
                    options: .regularExpression
                ) != nil
                if !hasAnySpendCue && combinedSource.range(of: rewardAmountPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    unit = .checklist
                    effectiveTarget = 0
                    if hasOnlySingleMatchingTier {
                        parsedTiers = []
                    }
                }
            }

            if abs(effectiveTarget - initialTarget) > 1e-6 || unit != initialUnit {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.campaignFieldBackfill.rawValue,
                    stage: stage,
                    action: initialTarget <= 0 ? .backfilled : .overrodeField,
                    field: "campaignTarget",
                    before: "\(initialUnit.rawValue):\(initialTarget)",
                    after: "\(unit.rawValue):\(effectiveTarget)",
                    note: "Normalized campaign targetValue/progressUnit against deterministic source threshold"
                )
            }
        }

        let resolvedUnit: ProgressUnit
        if effectiveTarget <= 0 && parsedTiers.isEmpty && (unit == .cny || unit == .usd) {
            resolvedUnit = .checklist
        } else if effectiveTarget > 0 && unit == .checklist {
            let isUSDSource = combinedSource.contains("USD") || combinedSource.contains("美元") || combinedSource.contains("$")
            resolvedUnit = isUSDSource ? .usd : .cny
        } else {
            resolvedUnit = unit
        }

        let cleanedReward = context.rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRewardDescription: String = {
            if !cleanedReward.isEmpty {
                let looksLikeSpendThresholdOnly = cleanedReward.range(
                    of: #"^(?:累计|单月|本月)?(?:消费|刷卡|支付|乘机)?满"#,
                    options: .regularExpression
                ) != nil && cleanedReward.range(
                    of: #"(?:返|赠|送|减|获|领|抽|享|券|金|红包|里程|积分|积点|cashback|credit|bonus)"#,
                    options: [.regularExpression, .caseInsensitive]
                ) == nil
                if looksLikeSpendThresholdOnly {
                    if let topTierReward = parsedTiers.last?.rewardDescription, !topTierReward.isEmpty {
                        return topTierReward
                    }
                    let summary = context.benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !summary.isEmpty { return summary }
                }
                let hasRewardAmountCue = cleanedReward.range(
                    of: #"(?:\$|¥|USD\s*|US\$\s*)?\d+(?:\.\d+)?\s*(?:元|美元|USD|%|折|里程|积分|积点|倍|张|份|次)"#,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil
                if context.policy.isEnabled(.campaignFieldBackfill), !hasRewardAmountCue, let topTierReward = parsedTiers.last?.rewardDescription, !topTierReward.isEmpty {
                    return topTierReward
                }
                return cleanedReward
            }
            if context.policy.isEnabled(.campaignFieldBackfill), let topTierReward = parsedTiers.last?.rewardDescription, !topTierReward.isEmpty {
                return topTierReward
            }
            return context.benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        let effectivePayoutTiming: String = {
            let cleaned = context.payoutTiming.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
            guard context.policy.isEnabled(.campaignFieldBackfill) else { return "" }
            if let regex = try? NSRegularExpression(
                pattern: #"((?:次月\d{1,2}日|次月月底|活动结束后\d+个?(?:工作日|自然日|天)|达标后\d+个?(?:工作日|天))[^\n，,。；;]{0,12}(?:入账|到账|发放|领取))"#
            ),
               let match = regex.firstMatch(in: combinedSource, range: NSRange(combinedSource.startIndex..<combinedSource.endIndex, in: combinedSource)),
               let r = Range(match.range(at: 1), in: combinedSource) {
                return String(combinedSource[r])
            }
            return ""
        }()

        let requiresEnrollment = combinedSource.contains("报名")
            || combinedSource.range(of: #"\benroll\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        context.suggestedCampaignLifecycle = (requiresEnrollment && !effectiveIsCompletionNotice) ? .pendingEnrollment : .inProgress

        let inferredRules = TransactionCampaignMatcher.inferDefaultRules(
            from: combinedSource,
            conditions: context.conditions,
            progressUnit: resolvedUnit
        )

        context.campaignDetails = CampaignDetails(
            recurrence: recurrence,
            recurrenceNote: recurrence == .oneTime ? "" : context.recurrenceNote.trimmingCharacters(in: .whitespacesAndNewlines),
            progressUnit: resolvedUnit,
            currentValue: 0,
            targetValue: effectiveTarget,
            tiers: parsedTiers,
            rewardDescription: effectiveRewardDescription,
            payoutTiming: effectivePayoutTiming,
            periodKey: CampaignCalendar.periodKey(for: recurrence, date: context.input.receivedAt),
            autoMatchRules: inferredRules
        )
    }
}
