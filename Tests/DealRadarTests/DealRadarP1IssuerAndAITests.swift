import Foundation
import Testing
@testable import DealRadar
@testable import DealRadarCore

@Suite("DealRadar P1 Issuer Registry & AI Optimization Tests")
struct DealRadarP1IssuerAndAITests {

    @Test("IssuerRegistry normalizes aliases, regional branches, and card networks while staying open-world")
    func issuerCanonicalization() {
        #expect(IssuerRegistry.resolve(rawIssuer: "招行信用卡", modelDomain: .bank) == ("招商银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "深圳农行", modelDomain: .bank) == ("中国农业银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "中国农业银行深圳市分行", modelDomain: .bank) == ("中国农业银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "运通", modelDomain: .bank) == ("美国运通", .cardNetwork))
        #expect(IssuerRegistry.resolve(rawIssuer: "银联", modelDomain: .payment) == ("中国银联", .cardNetwork))
        #expect(IssuerRegistry.resolve(rawIssuer: "国航", modelDomain: .airline) == ("中国国航", .airline))
        #expect(IssuerRegistry.resolve(rawIssuer: "东航", modelDomain: .airline) == ("中国东方航空", .airline))

        // Preserve Hong Kong distinction and unseen real institutions (open-world).
        #expect(IssuerRegistry.resolve(rawIssuer: "中银香港", modelDomain: .bank) == ("中银香港", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "宁波银行", modelDomain: .bank) == ("宁波银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "新加坡航空", modelDomain: .airline) == ("新加坡航空", .airline))
    }

    @Test("IssuerRegistry matches official SMS shortcodes and carrier gateways without false positives on phone numbers")
    func smsShortcodeGrounding() {
        #expect(IssuerRegistry.matchSenderShortcode("95555")?.canonicalName == "招商银行")
        #expect(IssuerRegistry.matchSenderShortcode("+8695533")?.canonicalName == "中国建设银行")
        #expect(IssuerRegistry.matchSenderShortcode("1069095599")?.canonicalName == "中国农业银行")
        #expect(IssuerRegistry.matchSenderShortcode("95583")?.canonicalName == "中国国航")
        #expect(IssuerRegistry.matchSenderShortcode("95516")?.domain == .cardNetwork)

        // Random personal mobile numbers ending in 95555 must NOT match.
        #expect(IssuerRegistry.matchSenderShortcode("13800195555") == nil)
        #expect(IssuerRegistry.matchSenderShortcode("+8613912395588") == nil)
    }

    @Test("Deterministic grounding extracts sender shortcode, bracket signatures, and exact URLs")
    func deterministicGroundingExtraction() {
        let hints = IssuerRegistry.extractGroundingHints(
            sender: "95555",
            text: "【招商银行】消费满10000元返50元刷卡金，点击 https://cmbchina.com/act/2026 报名。",
            ocrText: ""
        )
        #expect(hints.senderIssuer?.canonicalName == "招商银行")
        #expect(hints.bracketSignatures == ["招商银行"])
        #expect(hints.extractedURLs == ["https://cmbchina.com/act/2026"])

        let promptSection = hints.formattedForPrompt()
        #expect(promptSection.contains("招商银行"))
        #expect(promptSection.contains("https://cmbchina.com/act/2026"))
    }

    @Test("Deduplication and campaign auto-completion match across issuer shorthand aliases")
    func crossAliasDeduplicationAndMatching() {
        let now = Date()
        let existing = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                stage: .inProgress,
                progressUnit: .cny,
                currentValue: 5_000,
                targetValue: 10_000,
                rewardDescription: "30元立减金"
            ),
            issuerName: "招行",
            domain: .bank,
            title: "周三美食满100减50活动",
            expireTime: now.addingTimeInterval(5 * 86_400),
            sourceMessageID: "messages:a1",
            contentHash: "h-a1",
            rawText: "招行周三美食满100减50活动",
            discoveredAt: now
        )

        let incomingSame = DealItem(
            offerKind: .campaign,
            issuerName: "招商银行信用卡",
            domain: .bank,
            title: "周三美食满100减50活动",
            expireTime: now.addingTimeInterval(5 * 86_400),
            sourceMessageID: "messages:a2",
            contentHash: "h-a2",
            rawText: "招商银行周三美食满100减50",
            discoveredAt: now
        )

        if case .similarDeal(let matched) = DeduplicationService.findDuplicate(for: incomingSame, in: [existing]) {
            #expect(matched.id == existing.id)
        } else {
            Issue.record("Expected cross-alias duplicate match between 招行 and 招商银行信用卡")
        }

        let matchedCampaign = DeduplicationService.findMatchingActiveCampaign(
            issuerName: "招商银行",
            completionHint: "周三美食满100减50",
            incomingTitle: "30元立减金已达标",
            incomingRawText: "招商银行周三美食活动已达标",
            in: [existing]
        )
        #expect(matchedCampaign?.id == existing.id)
    }

    @Test("UserFeedbackMemory retrieves relevant user-edited examples and formats ignored vs active rules")
    func userFeedbackRetrieval() {
        let editedCampaign = DealItem(
            offerKind: .campaign,
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行消费进阶享多倍福气值",
            status: .unused,
            rawText: "【中国农业银行】消费进阶享多倍福气值，累计消费满2万元达标",
            userEdited: true
        )
        let ignoredPromo = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行信用卡分期费率5折",
            status: .ignored,
            rawText: "【中国银行】账单分期手续费限时5折优惠",
            userEdited: true
        )
        let uneditedDeal = DealItem(
            offerKind: .reward,
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行消费进阶享多倍福气值",
            status: .unused,
            rawText: "【中国农业银行】消费进阶享多倍福气值",
            userEdited: false
        )

        let examples = UserFeedbackMemory.retrieveRelevantExamples(
            for: "中国农业银行消费进阶享多倍福气值满3万元",
            from: [editedCampaign, ignoredPromo, uneditedDeal],
            limit: 2
        )
        #expect(examples.count == 1)
        #expect(examples.first?.issuerName == "中国农业银行")
        #expect(examples.first?.offerKind == .campaign)
        #expect(examples.first?.isDeal == true)

        let ignoredExamples = UserFeedbackMemory.retrieveRelevantExamples(
            for: "【中国银行】账单分期手续费5折邀请",
            from: [editedCampaign, ignoredPromo],
            limit: 2
        )
        #expect(ignoredExamples.first?.isDeal == false)
        #expect(ignoredExamples.first?.formattedLine().contains("isDeal=false") == true)
    }

    @Test("Deterministic post-validation guards explicit deadlines, completion cues, card-network grounding, and passphrase rewards")
    func deterministicEvalDrivenGuards() throws {
        // 1. Explicit deadline extraction overrides month-end rounding.
        let deadline = try #require(AIAnalyzerService.extractExplicitDeadlineDate(
            from: "【中国建设银行】20元星巴克代金券已发放，请于2026年9月15日前在建行生活App兑换使用。"
        ))
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: deadline)
        #expect(comps.year == 2026 && comps.month == 9 && comps.day == 15)

        let isoDeadline = try #require(AIAnalyzerService.extractExplicitDeadlineDate(
            from: "Spend $500 USD with your Visa card by 2026-10-31 to earn $25 statement credit."
        ))
        let isoComps = Calendar.current.dateComponents([.year, .month, .day], from: isoDeadline)
        #expect(isoComps.year == 2026 && isoComps.month == 10 && isoComps.day == 31)

        // 2. Completion notice cue rejects ordinary voucher/birthday drops while accepting true achievements.
        #expect(AIAnalyzerService.hasExplicitCompletionNoticeCue(in: "【中国南方航空】明珠会员生日礼遇：赠送您50元国内机票代金券一张") == false)
        #expect(AIAnalyzerService.hasExplicitCompletionNoticeCue(in: "【支付宝】恭喜您在“8月月月刷”活动中达标档位2，获得15元立减金") == true)

        // 3. Card-network grounding corrects mismatched small-model issuer.
        #expect(AIAnalyzerService.groundedCardNetworkIssuer(
            in: "VisaAlerts\nVisa Overseas Cashback Offer with your Visa card",
            currentIssuer: "美国运通"
        ) == "Visa")
        #expect(AIAnalyzerService.groundedCardNetworkIssuer(
            in: "Amex\n美国运通百夫长专属礼遇",
            currentIssuer: "美国运通"
        ) == nil)

        // 4. Passphrase-claim instant voucher normalizes from campaign -> reward.
        #expect(AIAnalyzerService.shouldNormalizeCampaignToReward(
            sourceText: "【微信支付】打开微信搜索口令：微信支付领10元立减金，即可直接领取满20减10元微信支付立减金。",
            hasDirectRedeemCode: false,
            isCompletionNotice: false,
            targetValue: 20,
            tiersCount: 0
        ) == true)

        // 5. Shortcode/signature grounding overrides unmentioned hallucinated bank issuer.
        let bocomHints = IssuerRegistry.extractGroundingHints(
            sender: "95559",
            text: "【交通银行】最红星期五每周福利！每周五单笔消费满100元享5%返现。",
            ocrText: ""
        )
        let groundedBOCOM = AIAnalyzerService.groundedCanonicalIssuer(
            hints: bocomHints,
            sourceWithSender: "95559\n【交通银行】最红星期五每周福利！",
            currentIssuer: "中国农业银行",
            currentDomain: .bank
        )
        #expect(groundedBOCOM?.issuerName == "交通银行")

        // 6. Deterministic campaign target fallback recovers omitted count targets and multi-tier top targets.
        let countFallback = try #require(AIAnalyzerService.extractDeterministicCampaignTarget(
            from: "【中国工商银行】每月使用工行信用卡微信支付满5笔（单笔满18元），即可领取30元微信立减金。"
        ))
        #expect(countFallback.unit == .count && countFallback.targetValue == 5)

        let multiTierFallback = try #require(AIAnalyzerService.extractDeterministicCampaignTarget(
            from: "累计消费满5000元赠20元刷卡金，满20000元赠88元刷卡金。"
        ))
        #expect(multiTierFallback.unit == .cny && multiTierFallback.targetValue == 20_000 && multiTierFallback.isMultiTierMax == true)
    }

    @Test("Typed @Generable enums and guardrail URL masking/restoration preserve domain semantics cleanly")
    func typedGenerableEnumsAndGuardrailFallback() {
        #expect(AFMMessageIntent.actionableDeal.isActionable == true)
        #expect(AFMMessageIntent.cardLimitOrPaidInstallment.isActionable == false)
        #expect(AFMMessageIntent.enrollmentReceipt.isActionable == false)
        #expect(AFMMessageIntent.autoCreditedNotice.isActionable == false)
        #expect(AFMMessageIntent.insuranceOrWealth.isActionable == false)
        #expect(AFMMessageIntent.nonTargetBrandPromo.isActionable == false)
        #expect(AFMMessageIntent.routinePointsOrAccountNoise.isActionable == false)

        #expect(DealDomain.fromModelOutput(AFMDealDomain.bank.domainRaw) == .bank)
        #expect(DealDomain.fromModelOutput(AFMDealDomain.cardNetwork.domainRaw) == .cardNetwork)
        #expect(DealDomain.fromModelOutput(AFMDealDomain.payment.domainRaw) == .payment)
        #expect(DealDomain.fromModelOutput(AFMDealDomain.airline.domainRaw) == .airline)
        #expect(AFMDealDomain.none.domainRaw.isEmpty)

        #expect(OfferKind.fromModelOutput(AFMOfferKind.campaign.offerKindRaw) == .campaign)
        #expect(OfferKind.fromModelOutput(AFMOfferKind.reward.offerKindRaw) == .reward)
        #expect(CampaignRecurrence.fromModelOutput(AFMRecurrence.oneTime.recurrenceRaw) == .oneTime)
        #expect(CampaignRecurrence.fromModelOutput(AFMRecurrence.monthly.recurrenceRaw) == .monthly)
        #expect(ProgressUnit.fromModelOutput(AFMProgressUnit.usd.progressUnitRaw) == .usd)
        #expect(ProgressUnit.fromModelOutput(AFMProgressUnit.points.progressUnitRaw) == .points)

        let body = "【招商银行】尾号1234点击 https://example.invalid/a 与 https://t.invalid/b 领取。"
        let masked = AIAnalyzerService.maskSensitiveTokensForGuardrailRetry(body)
        #expect(!masked.contains("https://example.invalid/a"))
        #expect(!masked.contains("尾号1234"))
        #expect(masked.contains("[URL_1]"))
        #expect(masked.contains("[URL_2]"))

        let restored = AIAnalyzerService.restoreMaskedURLs(["[URL_2]", "[URL_1]", "https://other.invalid/c"], from: body)
        #expect(restored == ["https://t.invalid/b", "https://example.invalid/a", "https://other.invalid/c"])
    }
}
