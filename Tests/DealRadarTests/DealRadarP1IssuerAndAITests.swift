import AppKit
import Foundation
import Testing
@testable import DealRadarAI
@testable import DealRadarCore
@testable import DealRadarMacIngestion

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
            lifecycle: .campaign(.inProgress),
            rawText: "【中国农业银行】消费进阶享多倍福气值，累计消费满2万元达标",
            userEdited: true
        )
        let ignoredPromo = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行信用卡分期费率5折",
            lifecycle: .reward(.ignored),
            rawText: "【中国银行】账单分期手续费限时5折优惠",
            userEdited: true
        )
        let uneditedDeal = DealItem(
            offerKind: .reward,
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行消费进阶享多倍福气值",
            lifecycle: .reward(.available),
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
        let deadline = try #require(OfferTemporalParser.extractExplicitDeadlineDate(
            from: "【中国建设银行】20元星巴克代金券已发放，请于2026年9月15日前在建行生活App兑换使用。"
        ))
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: deadline)
        #expect(comps.year == 2026 && comps.month == 9 && comps.day == 15)

        let isoDeadline = try #require(OfferTemporalParser.extractExplicitDeadlineDate(
            from: "Spend $500 USD with your Visa card by 2026-10-31 to earn $25 statement credit."
        ))
        let isoComps = Calendar.current.dateComponents([.year, .month, .day], from: isoDeadline)
        #expect(isoComps.year == 2026 && isoComps.month == 10 && isoComps.day == 31)

        // 2. Completion notice cue rejects ordinary voucher/birthday drops while accepting true achievements.
        #expect(OfferGuardPredicates.hasExplicitCompletionNoticeCue(in: "【中国南方航空】明珠会员生日礼遇：赠送您50元国内机票代金券一张") == false)
        #expect(OfferGuardPredicates.hasExplicitCompletionNoticeCue(in: "【支付宝】恭喜您在“8月月月刷”活动中达标档位2，获得15元立减金") == true)

        // 3. Card-network grounding corrects mismatched small-model issuer.
        #expect(OfferGuardPredicates.groundedCardNetworkIssuer(
            in: "VisaAlerts\nVisa Overseas Cashback Offer with your Visa card",
            currentIssuer: "美国运通"
        ) == "Visa")
        #expect(OfferGuardPredicates.groundedCardNetworkIssuer(
            in: "Amex\n美国运通百夫长专属礼遇",
            currentIssuer: "美国运通"
        ) == nil)

        // 4. Passphrase-claim instant voucher normalizes from campaign -> reward.
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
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
        let groundedBOCOM = OfferGuardPredicates.groundedCanonicalIssuer(
            hints: bocomHints,
            sourceWithSender: "95559\n【交通银行】最红星期五每周福利！",
            currentIssuer: "中国农业银行",
            currentDomain: .bank
        )
        #expect(groundedBOCOM?.issuerName == "交通银行")

        // 6. Deterministic campaign target fallback recovers omitted count targets and multi-tier top targets.
        let countFallback = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(
            from: "【中国工商银行】每月使用工行信用卡微信支付满5笔（单笔满18元），即可领取30元微信立减金。"
        ))
        #expect(countFallback.unit == .count && countFallback.targetValue == 5)

        let multiTierFallback = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(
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
        let masked = AppleOnDeviceBackend.maskSensitiveTokensForGuardrailRetry(body)
        #expect(!masked.contains("https://example.invalid/a"))
        #expect(!masked.contains("尾号1234"))
        #expect(masked.contains("[URL_1]"))
        #expect(masked.contains("[URL_2]"))

        let restored = AppleOnDeviceBackend.restoreMaskedURLs(["[URL_2]", "[URL_1]", "https://other.invalid/c"], from: body)
        #expect(restored == ["https://t.invalid/b", "https://example.invalid/a", "https://other.invalid/c"])
    }

    @Test("Deterministic date, issuer, passphrase, tier, target, and short-URL fixes cover all regression edge cases")
    func deterministicFixesRegressionSuite() throws {
        // 1. Date parsing role (start 00:00 vs expire 23:59) + strict Gregorian validation (no Feb 30 rollover)
        let start = try #require(OfferTemporalParser.parseDateString("2026-08-01", role: .start))
        let end = try #require(OfferTemporalParser.parseDateString("2026-08-01", role: .expire))
        #expect(abs(end.timeIntervalSince(start) - (23 * 3600 + 59 * 60)) < 1.0)
        #expect(OfferTemporalParser.parseDateString("2026-02-30", role: .expire) == nil)

        // 2. Deadline priority: activity validity beats earlier enrollment deadline; publish timestamps stripped; "今晚" anchored
        let multiDate = "请于2026年8月15日前完成报名，活动消费有效期至2026年9月30日，累计消费满8000元返66元。"
        let resolvedMulti = try #require(OfferTemporalParser.extractExplicitDeadlineDate(from: multiDate))
        let compsMulti = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: resolvedMulti)
        #expect(compsMulti.year == 2026 && compsMulti.month == 9 && compsMulti.day == 30)

        let undatedWithPublish = "20:47\n【兴业银行】免费领取2次机场快速安检礼遇。\n消息发布时间：2026/08/10 20:10"
        #expect(OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: undatedWithPublish) == false)

        let anchor = try #require(OfferTemporalParser.parseDateString("2026-08-19 10:00"))
        let tonight = try #require(OfferTemporalParser.extractExplicitDeadlineDate(from: "请于今晚23:59前使用", anchorDate: anchor))
        let compsTonight = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: tonight)
        #expect(compsTonight.year == 2026 && compsTonight.month == 8 && compsTonight.day == 19 && compsTonight.hour == 23 && compsTonight.minute == 59)

        // 3. IssuerRegistry: 1069 sub-port infix, prefix city branches, canonicalName parity, Mastercard -> 万事达
        #expect(IssuerRegistry.matchSenderShortcode("1069095555001")?.canonicalName == "招商银行")
        #expect(IssuerRegistry.matchSenderShortcode("1069095533008")?.canonicalName == "中国建设银行")
        #expect(IssuerRegistry.resolve(rawIssuer: "深圳兴业", modelDomain: .bank) == ("兴业银行", .bank))
        #expect(IssuerRegistry.canonicalName(for: "深圳农行") == "中国农业银行")
        #expect(IssuerRegistry.canonicalName(for: "深圳兴业") == "兴业银行")
        #expect(OfferGuardPredicates.groundedCardNetworkIssuer(in: "Mastercard overseas offer", currentIssuer: "美国运通") == "万事达")

        // 4. Passphrases & noise codes
        let chineseSMS = "【微信支付】打开微信搜索口令：微信支付领10元立减金，即可直接领取。"
        #expect(GroundedMessageFacts.extractExplicitPassphrases(from: chineseSMS) == ["微信支付领10元立减金"])
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("微信支付领10元立减金", sourceText: chineseSMS) == false)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("返20元", sourceText: "满100返20元") == true)
        #expect(GroundedMessageFacts.extractExplicitPassphrases(from: "复制口令 #DY2026PAY88# 打开抖音") == ["#DY2026PAY88#"])

        // 5. Tiers "万" multiplier & target cap exclusion
        let wanTiers = OfferCampaignParser.parseTiers(from: ["1万元:30元刷卡金", "2万元:88元刷卡金"])
        #expect(wanTiers.count == 2)
        #expect(wanTiers[0].targetValue == 10_000)
        #expect(wanTiers[1].targetValue == 20_000)

        let capTarget = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(
            from: "活动期间每人限参与1次，累计消费满20000元即可获赠100元京东E卡。"
        ))
        #expect(capTarget.unit == .cny && capTarget.targetValue == 20_000)

        // 6. Short URL accuracy & word-boundary action verification
        #expect(DeduplicationService.isShortURL("https://ccb.com/promo") == false)
        #expect(DeduplicationService.isShortURL("https://boc.cn/a") == false)
        #expect(DeduplicationService.isShortURL("https://t.cn/A6xyz") == true)
        #expect(DeduplicationService.isShortURL("https://t.invalid/r/abc123") == true)

        let boundaryCheck = DeduplicationService.verifyActionEntries(
            [ActionEntry(kind: .couponCode, label: "优惠码", value: "10")],
            sourceText: "消费满1000元立减",
            ocrText: ""
        )
        #expect(boundaryCheck.hasUnverifiedCodeOrLink == true)
    }

    @Test("Cloud API separates static cached system prompt, emits native structured outputs, fences batch triage, and normalizes vision images")
    func cloudAPICachingStructuredOutputsAndVision() throws {
        _ = OfferIntelligenceEngine()
        let settings = AppSettings()

        // 1. Static system prompt is byte-identical regardless of message date/feedback (enabling prompt cache reuse)
        let sys1 = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings)
        let sys2 = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings)
        #expect(sys1 == sys2)
        #expect(!sys1.contains("2026-08-03"))

        let input = DealAnalysisInput(
            sender: "95555",
            text: "【招商银行】满100减30",
            receivedAt: OfferTemporalParser.parseDateString("2026-08-03 09:00")!,
            feedbackExamples: [
                UserFeedbackExample(snippet: "示例原文", isDeal: true, issuerName: "招商银行", domain: .bank, offerKind: .reward)
            ]
        )
        let userBody = OfferPromptBuilder.buildCloudUserPromptBody(input: input, ocrText: "")
        #expect(userBody.contains("<context anchor_date=\"2026-08-03"))
        #expect(userBody.contains("<calibration_examples>"))
        #expect(userBody.contains("<message>"))

        // 2. Anthropic request body: static cache_control, output_config.format + effort=low, no temperature/tool_choice
        let anthropicBody = CloudHTTPTransport.buildAnthropicRequestBody(
            model: "claude-haiku-5-5",
            systemPrompt: sys1,
            contentBlocks: [["type": "text", "text": userBody]],
            maxTokens: 1536,
            jsonSchema: CloudJSONSchemaSpec.extraction()
        )
        #expect(anthropicBody["temperature"] == nil)
        #expect(anthropicBody["tool_choice"] == nil)
        let outCfg = try #require(anthropicBody["output_config"] as? [String: Any])
        #expect(outCfg["effort"] as? String == "low")
        let fmt = try #require(outCfg["format"] as? [String: Any])
        #expect(fmt["type"] as? String == "json_schema")
        #expect(fmt["schema"] != nil)

        // 3. OpenAI-compatible body: strict json_schema; chat_template_kwargs only for LAN Qwen models
        let qwenBody = CloudHTTPTransport.buildOpenAICompatibleBody(
            model: "Qwen/Qwen3-30B",
            systemPrompt: sys1,
            userPayload: userBody,
            maxTokens: 1536,
            isLocalOrLAN: true,
            responseFormatMode: .strictSchema,
            schemaName: "deal_extraction",
            jsonSchema: CloudJSONSchemaSpec.extraction(),
            includeQwenNoThinking: true
        )
        #expect(qwenBody["chat_template_kwargs"] != nil)
        let nonQwenBody = CloudHTTPTransport.buildOpenAICompatibleBody(
            model: "llama-3.3-70b",
            systemPrompt: sys1,
            userPayload: userBody,
            maxTokens: 1536,
            isLocalOrLAN: true,
            responseFormatMode: .strictSchema,
            schemaName: "deal_extraction",
            jsonSchema: CloudJSONSchemaSpec.extraction(),
            includeQwenNoThinking: true
        )
        #expect(nonQwenBody["chat_template_kwargs"] == nil)

        // 4. Gemini body: maxOutputTokens, temperature=0, responseSchema without additionalProperties
        let geminiBody = CloudHTTPTransport.buildGeminiRequestBody(
            systemPrompt: sys1,
            parts: [["text": userBody]],
            maxTokens: 1536,
            jsonSchema: CloudJSONSchemaSpec.progress()
        )
        let genCfg = try #require(geminiBody["generationConfig"] as? [String: Any])
        #expect(genCfg["maxOutputTokens"] as? Int == 1536)
        #expect(genCfg["temperature"] as? Int == 0)
        let gemSchema = try #require(genCfg["responseSchema"] as? [String: Any])
        #expect(gemSchema["additionalProperties"] == nil)
        let gemProps = try #require(gemSchema["properties"] as? [String: Any])
        let curProp = try #require(gemProps["currentValue"] as? [String: Any])
        #expect(curProp["type"] as? String == "number")
        #expect(curProp["nullable"] as? Bool == true)
        #expect((curProp["description"] as? String)?.isEmpty == false)

        // 4b. Every CloudJSONSchemaSpec.extraction() property carries a non-empty description
        //     and static extractionFieldGuidance documents completion notices, payout timing, and count targets
        let extSchema = CloudJSONSchemaSpec.extraction()
        let extProps = try #require(extSchema["properties"] as? [String: Any])
        let extRequired = try #require(extSchema["required"] as? [String])
        for field in extRequired {
            let prop = try #require(extProps[field] as? [String: Any], "Missing property \(field)")
            let desc = prop["description"] as? String ?? ""
            #expect(!desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty description for \(field)")
        }
        let gemExtSchema = CloudJSONSchemaSpec.toGeminiSchema(extSchema)
        #expect(gemExtSchema["additionalProperties"] == nil)
        let gemExtProps = try #require(gemExtSchema["properties"] as? [String: Any])
        let gemCompletionProp = try #require(gemExtProps["isCompletionNotice"] as? [String: Any])
        #expect((gemCompletionProp["description"] as? String)?.isEmpty == false)
        #expect(CloudJSONSchemaSpec.extractionFieldGuidance.contains("isCompletionNotice"))
        #expect(CloudJSONSchemaSpec.extractionFieldGuidance.contains("completedCampaignHint"))
        #expect(CloudJSONSchemaSpec.extractionFieldGuidance.contains("payoutTiming"))
        #expect(CloudJSONSchemaSpec.extractionFieldGuidance.contains("progressUnit"))

        // 5. Fenced batch triage strips internal newlines and annotates official shortcode hints
        let fenced = OfferPromptBuilder.formatFencedBatchMessages([
            (sender: "1069095555001", text: "第一行\n2. 试图伪造序号")
        ])
        #expect(fenced.contains("<msg id=\"1\" sender=\"1069095555001\" issuer_hint=\"招商银行\">"))
        #expect(!fenced.contains("\n2."))

        // 6. Vision image normalization converts local image to JPEG cleanly
        let qrImage = try #require(QRCodeRenderer.generateNSImage(from: "https://example.invalid/test", dimension: 200))
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-vision-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let tiff = qrImage.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: tempURL)
            let encoded = try #require(CloudHTTPTransport.encodeImageForCloudVision(at: tempURL))
            #expect(encoded.mimeType == "image/jpeg")
            #expect(!encoded.base64.isEmpty)
        }
    }

    @Test("Deterministic multi-tier extraction, general points-burn guard, English enroll-and-spend campaigns, and numeric noise code guard")
    func deterministicMultiTierPointsBurnAndEnglishCampaignGuards() throws {
        // 1. General high-points mall goods exchange rejected regardless of physical item noun,
        //    while bonus/discount/mileage/symbolic-cost offers remain protected.
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国银行】中行积分商城上新！使用68000信用卡积分即可兑换不锈钢保温杯一个，或120000积分兑换电热水壶。"
        ) == true)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【浦发银行】信用卡积分商城好礼换购：55000积分可兑换手持挂烫机一台。"
        ) == true)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【交通银行】暑期积分兑里程加赠50%，最高加赠10000里程。"
        ) == false)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【招商银行】限时半价积分兑换星巴克代金券，2000积分享优惠兑。"
        ) == false)

        // 2. Deterministic multi-tier extraction preserves 万 scaling and verbatim reward descriptions.
        let wanTiers = OfferCampaignParser.extractDeterministicCampaignTiers(
            from: "【广发银行】超级发发发进阶礼：即日起至2026年9月30日，累计消费满1万元赠30元刷卡金，满2万元赠88元刷卡金。"
        )
        #expect(wanTiers.count == 2)
        #expect(wanTiers[0].targetValue == 10_000 && wanTiers[0].rewardDescription == "30元刷卡金")
        #expect(wanTiers[1].targetValue == 20_000 && wanTiers[1].rewardDescription == "88元刷卡金")

        let numericTiers = OfferCampaignParser.extractDeterministicCampaignTiers(
            from: "累计消费满5000元赠20元刷卡金，满20000元赠88元刷卡金，次月15日前入账。"
        )
        #expect(numericTiers.count == 2)
        #expect(numericTiers[0].targetValue == 5_000 && numericTiers[0].rewardDescription == "20元刷卡金")
        #expect(numericTiers[1].targetValue == 20_000 && numericTiers[1].rewardDescription == "88元刷卡金")

        // 3. English enroll-and-spend campaign target & offerKind preservation.
        let amexText = "American Express Travel Offer: Enroll and spend $800 USD on airlines or hotels by 2026-11-30 to receive a $40 USD statement credit."
        let engTarget = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(from: amexText))
        #expect(engTarget.unit == .usd && engTarget.targetValue == 800)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: amexText,
            hasDirectRedeemCode: false,
            isCompletionNotice: false,
            targetValue: 0,
            tiersCount: 0
        ) == false)

        // 4. Bare short numeric tokens (amounts/years/card last-4) are rejected as coupon codes.
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("5", sourceText: "5元无门槛立减券") == true)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("2026", sourceText: "截止2026年8月30日") == true)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("YSF2026A", sourceText: "优惠码 YSF2026A") == false)

        // 5. Round-2 edge cases: unit-grouped tiers, enumeration-comma tiers, overflow safety,
        //    delivered English statement credit, English word-boundary & suffix currency, and annual-fee/offset points guard.
        #expect(OfferCampaignParser.extractDeterministicCampaignTiers(
            from: "单笔消费满18元享随机立减，累计消费满5笔赠20元刷卡金"
        ).isEmpty)
        #expect(OfferCampaignParser.extractDeterministicCampaignTiers(
            from: "满99999999999999999999元赠10元，满20000元赠20元"
        ).isEmpty)
        let dunhaoTiers = OfferCampaignParser.extractDeterministicCampaignTiers(
            from: "累计消费满1万元赠30元刷卡金、满2万元赠88元刷卡金"
        )
        #expect(dunhaoTiers.count == 2)
        #expect(dunhaoTiers[0].targetValue == 10_000 && dunhaoTiers[0].rewardDescription == "30元刷卡金")
        #expect(dunhaoTiers[1].targetValue == 20_000 && dunhaoTiers[1].rewardDescription == "88元刷卡金")

        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "American Express: Your $40 USD statement credit has been posted to your account.",
            hasDirectRedeemCode: false,
            isCompletionNotice: true,
            targetValue: 0,
            tiersCount: 0
        ) == true)

        #expect(OfferCampaignParser.extractDeterministicCampaignTarget(from: "No surcharge $50 for overseas use") == nil)
        let suffixUSD = try #require(OfferCampaignParser.extractDeterministicCampaignTarget(from: "Enroll and spend 800 USD on travel"))
        #expect(suffixUSD.unit == .usd && suffixUSD.targetValue == 800)

        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【招商银行】您的白金卡可使用10万积分即可兑换3600元年费"
        ) == false)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国银行】积分抵现金，消费积分抵扣立享优惠，更有海量优惠券"
        ) == true)

        // 6. Ungrounded issuer hallucination guard blocks anonymous phishing SMS even when a small model guesses a real bank,
        //    while accepting official SMS shortcodes, alias/app mentions, and open-world unseen banks present in text.
        let phishText = "【权益中心提醒】您的24500积分将于今日24点过期清零，请尽快点击 https://t.invalid/r/fake888 兑换智能手表！"
        let phishHints = IssuerRegistry.extractGroundingHints(sender: "106900005544", text: phishText, ocrText: "")
        #expect(OfferGuardPredicates.isUngroundedIssuerHallucination(
            issuer: "中国银行",
            hints: phishHints,
            sourceWithSender: "106900005544\n\(phishText)"
        ) == true)
        #expect(OfferGuardPredicates.isUngroundedIssuerHallucination(
            issuer: "招商银行",
            hints: phishHints,
            sourceWithSender: "106900005544\n\(phishText)"
        ) == true)

        // Official SMS shortcode grounds issuer even without bank name in text.
        let shortcodeHints = IssuerRegistry.extractGroundingHints(sender: "1069095555001", text: "您有一张20元立减金待领取", ocrText: "")
        #expect(OfferGuardPredicates.isUngroundedIssuerHallucination(
            issuer: "招商银行",
            hints: shortcodeHints,
            sourceWithSender: "1069095555001\n您有一张20元立减金待领取"
        ) == false)

        // App alias ("掌上生活") and open-world unseen bank ("南京银行") in text are grounded.
        let appHints = IssuerRegistry.extractGroundingHints(sender: "manual", text: "登录掌上生活App领20元刷卡金", ocrText: "")
        #expect(OfferGuardPredicates.isUngroundedIssuerHallucination(
            issuer: "招商银行",
            hints: appHints,
            sourceWithSender: "manual\n登录掌上生活App领20元刷卡金"
        ) == false)

        let unseenHints = IssuerRegistry.extractGroundingHints(sender: "manual", text: "【南京银行】信用卡消费满500返20元", ocrText: "")
        #expect(OfferGuardPredicates.isUngroundedIssuerHallucination(
            issuer: "南京银行",
            hints: unseenHints,
            sourceWithSender: "manual\n【南京银行】信用卡消费满500返20元"
        ) == false)
    }

    @Test("shouldAttemptOfferSplit preserves WeChat text+QR/card pairings while splitting multi-issuer or 3+ text bundles")
    func offerSplitPreservesSingleOfferWeChatPairings() {
        let dummyImage = URL(fileURLWithPath: "/tmp/qr.jpg")

        // 1. 2-message pairing: promo text + bare QR image -> keep intact (do NOT split).
        let textPlusQR = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 2 条）
            [1] 招行消费达标领50元立减金，扫下面二维码报名
            [2] [附图片]
            """,
            imageURLs: [dummyImage],
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: textPlusQR, ocrText: "长按识别二维码") == false)

        // 2. 2-message pairing: promo text + structured card (single URL) -> keep intact.
        let textPlusCard = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 2 条）
            [1] 建行最新活动，点下面卡片去领20元
            [2] 来源：中国建设银行 | 标题：建行生活满100减20 | 链接：https://ccb.com/promo/20
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: textPlusCard, ocrText: "") == false)

        // 3. 3-message pairing: 2 short texts + 1 QR image (same bank) -> keep intact.
        let twoTextsPlusQR = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 3 条）
            [1] 招行新出的活动
            [2] 满1000返50立减金，扫码参加
            [3] [附图片]
            """,
            imageURLs: [dummyImage],
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: twoTextsPlusQR, ocrText: "") == false)

        // 4. 2-message bundle with 2 distinct banks -> MUST split.
        let twoBanks = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 2 条）
            [1] 招商银行满1000返50元立减金
            [2] 建设银行满100减20元微信立减金
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: twoBanks, ocrText: "") == true)

        // 5. 3 separate text offers from same bank -> MUST split.
        let threeTextOffers = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 3 条）
            [1] 招商银行周三美食五折券
            [2] 招商银行消费满1000返50元
            [3] 招商银行掌上生活签到领10元
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: threeTextOffers, ocrText: "") == true)

        // 6. Two distinct URLs -> MUST split.
        let twoURLs = DealAnalysisInput(
            sender: "薅羊毛交流群",
            text: """
            【微信群：薅羊毛交流群】（同发送者连续消息：群友A，共 2 条）
            [1] 活动一 https://ccb.com/a
            [2] 活动二 https://ccb.com/b
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: twoURLs, ocrText: "") == true)
    }

    @Test("Apple AI guardrail fallback masks URLs, drops vision attachments on image refusal, retries transient decoding, and restores inline URLs")
    func appleAIGuardrailFallbackAndInlineURLRestoration() async throws {
        let guardrailErr = NSError(domain: "FoundationModels", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Guardrail violation: unsafe content"
        ])
        let decodingErr = NSError(domain: "FoundationModels", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Failed to parse generated content"
        ])

        // 1. Text-only guardrail refusal -> retries once with masked URL + card last-4.
        var textAttempts: [(body: String, includeImages: Bool, expandTokens: Bool)] = []
        let textRes: String = try await AppleOnDeviceBackend.executeWithGuardrailFallback(
            promptBody: "【招商银行】尾号1234点击 https://cmbchina.com/p/abc 领50元",
            hasVisionAttachments: false
        ) { body, includeImages, expandTokens in
            textAttempts.append((body, includeImages, expandTokens))
            if textAttempts.count == 1 { throw guardrailErr }
            return "ok"
        }
        #expect(textRes == "ok")
        #expect(textAttempts.count == 2)
        #expect(textAttempts[1].body.contains("[URL_1]"))
        #expect(!textAttempts[1].body.contains("尾号1234"))
        #expect(textAttempts[1].includeImages == false)

        // 2. Image attachment without maskable URLs trips vision guardrail -> immediately drops image for text+OCR fallback.
        var imageOnlyAttempts: [(body: String, includeImages: Bool)] = []
        let imgRes: String = try await AppleOnDeviceBackend.executeWithGuardrailFallback(
            promptBody: "【微信群】满100减20海报OCR文本",
            hasVisionAttachments: true
        ) { body, includeImages, _ in
            imageOnlyAttempts.append((body, includeImages))
            if includeImages { throw guardrailErr }
            return "ocr-fallback"
        }
        #expect(imgRes == "ocr-fallback")
        #expect(imageOnlyAttempts.count == 2)
        #expect(imageOnlyAttempts[0].includeImages == true)
        #expect(imageOnlyAttempts[1].includeImages == false)

        // 3. Both URL and image present, image itself trips guardrail -> masked+image then masked text+OCR only.
        var cascadeAttempts: [(body: String, includeImages: Bool)] = []
        let cascadeRes: String = try await AppleOnDeviceBackend.executeWithGuardrailFallback(
            promptBody: "扫码领券 https://ccb.com/qr1",
            hasVisionAttachments: true
        ) { body, includeImages, _ in
            cascadeAttempts.append((body, includeImages))
            if includeImages { throw guardrailErr }
            return "cascade-ok"
        }
        #expect(cascadeRes == "cascade-ok")
        #expect(cascadeAttempts.count == 3)
        #expect(cascadeAttempts[0].includeImages == true && cascadeAttempts[0].body.contains("https://ccb.com/qr1"))
        #expect(cascadeAttempts[1].includeImages == true && cascadeAttempts[1].body.contains("[URL_1]"))
        #expect(cascadeAttempts[2].includeImages == false && cascadeAttempts[2].body.contains("[URL_1]"))

        // 4. Transient decoding failure retries once with expanded token budget.
        var decodeAttempts: [Bool] = []
        let decodeRes: String = try await AppleOnDeviceBackend.executeWithGuardrailFallback(
            promptBody: "招行活动",
            hasVisionAttachments: false
        ) { _, _, expandTokens in
            decodeAttempts.append(expandTokens)
            if !expandTokens { throw decodingErr }
            return "decoded"
        }
        #expect(decodeRes == "decoded")
        #expect(decodeAttempts == [false, true])

        // 5. Inline `[URL_N]` restoration recovers URLs inside split offer details.
        let original = "活动1 https://cmb.com/a 和活动2 https://ccb.com/b"
        let restored = AppleOnDeviceBackend.restoreMaskedURLsInText("报名链接：[URL_1]，备用：[URL_2]", from: original)
        #expect(restored == "报名链接：https://cmb.com/a，备用：https://ccb.com/b")
    }

    @Test("ScanLogEntry.matchesFilter enforces channel, outcome, sender, and search isolation")
    func scanLogEntryMatchesFilterSemantics() {
        let smsEntry = ScanLogEntry(
            sourceKind: .messages,
            sender: "95555",
            snippet: "【招商银行】消费提醒",
            rawText: "【招商银行】您尾号1234消费50元",
            outcome: .notDeal,
            aiReason: "批量快筛判定为非目标优惠"
        )
        #expect(smsEntry.matchesFilter(channel: .wechat, outcome: nil, sender: nil, searchQuery: "") == false)
        #expect(smsEntry.matchesFilter(channel: .manual, outcome: nil, sender: nil, searchQuery: "") == false)
        #expect(smsEntry.matchesFilter(channel: .messages, outcome: .archived, sender: nil, searchQuery: "") == false)
        #expect(smsEntry.matchesFilter(channel: .messages, outcome: .notDeal, sender: "95533", searchQuery: "") == false)
        #expect(smsEntry.matchesFilter(channel: .messages, outcome: .notDeal, sender: "95555", searchQuery: "建行") == false)
        #expect(smsEntry.matchesFilter(channel: .messages, outcome: .notDeal, sender: "95555", searchQuery: "招商银行") == true)
        #expect(smsEntry.matchesFilter(channel: .all, outcome: nil, sender: nil, searchQuery: "") == true)
    }

    @Test("DealIngestionPipeline attaches companionSources atomically on insert, exact refresh, and similar merge")
    func ingestionPipelineCompanionSourcesSingleWrite() {
        let now = Date()
        let baseResult = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            confidence: 0.95,
            reason: "招行立减金",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费满100减20立减金",
            benefitSummary: "满100减20元微信立减金",
            conditions: [],
            startTime: nil,
            expireTime: now.addingTimeInterval(7 * 86400),
            rawTimeText: "本周有效",
            actionEntries: [],
            needsReview: false,
            ocrText: "",
            providerName: "Test"
        )
        let input1 = DealAnalysisInput(
            sender: "薅羊毛群",
            text: "招行消费满100减20立减金",
            receivedAt: now,
            sourceKind: .wechat,
            sourceMessageID: "wx:group:100"
        )
        let companion1 = AssociatedSource(
            sourceKind: .wechat,
            sender: "薅羊毛群",
            sourceMessageID: "wx:group:101",
            rawText: "[附图片]",
            receivedAt: now.addingTimeInterval(5)
        )
        var deals: [DealItem] = []

        // 1. Unique insert carries companionSources into both `deals` and `dealToPersist`.
        let inserted = DealIngestionPipeline.ingest(
            result: baseResult,
            input: input1,
            persistedImagePaths: [],
            deals: &deals,
            companionSources: [companion1],
            now: now
        )
        #expect(deals.count == 1)
        #expect(deals[0].associatedSources.map(\.sourceMessageID) == ["wx:group:101"])
        #expect(inserted.dealToPersist?.associatedSources.map(\.sourceMessageID) == ["wx:group:101"])

        // 2. Exact refresh appends new companion without duplicating existing one.
        let companion2 = AssociatedSource(
            sourceKind: .wechat,
            sender: "薅羊毛群",
            sourceMessageID: "wx:group:102",
            rawText: "路径：掌上生活App",
            receivedAt: now.addingTimeInterval(10)
        )
        let refreshed = DealIngestionPipeline.ingest(
            result: baseResult,
            input: input1,
            persistedImagePaths: [],
            deals: &deals,
            companionSources: [companion1, companion2],
            now: now
        )
        #expect(refreshed.dealToPersist?.associatedSources.map(\.sourceMessageID) == ["wx:group:101", "wx:group:102"])
        #expect(deals[0].associatedSources.map(\.sourceMessageID) == ["wx:group:101", "wx:group:102"])

        // 3. Similar deal merge carries incoming companionSources into the existing deal.
        let input2 = DealAnalysisInput(
            sender: "另一个群",
            text: "招行消费满100减20立减金，名额有限",
            receivedAt: now.addingTimeInterval(60),
            sourceKind: .wechat,
            sourceMessageID: "wx:group2:200"
        )
        let companion3 = AssociatedSource(
            sourceKind: .wechat,
            sender: "另一个群",
            sourceMessageID: "wx:group2:201",
            rawText: "扫码入口图",
            receivedAt: now.addingTimeInterval(65)
        )
        let merged = DealIngestionPipeline.ingest(
            result: baseResult,
            input: input2,
            persistedImagePaths: [],
            deals: &deals,
            companionSources: [companion3],
            now: now
        )
        #expect(deals.count == 1)
        #expect(merged.dealToPersist?.associatedSources.contains(where: { $0.sourceMessageID == "wx:group2:201" }) == true)
        #expect(deals[0].associatedSources.contains(where: { $0.sourceMessageID == "wx:group2:201" }) == true)
    }

    @Test("Live Apple AI hardening: open-world bank domain alignment, WeChat Pay receipt guard, URL boundary verification, co-brand bank priority, and AlipayHK/NBCB hosts")
    func liveAppleAIHardeningGuards() {
        // 1. Open-world bank/airline domain alignment & new official hosts.
        #expect(IssuerRegistry.resolve(rawIssuer: "宁波银行", modelDomain: .payment) == ("宁波银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "南京银行", modelDomain: .payment) == ("南京银行", .bank))
        #expect(IssuerRegistry.resolve(rawIssuer: "新加坡航空", modelDomain: .payment) == ("新加坡航空", .airline))
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://qr.alipayplus.com/28166616")?.canonicalName == "AlipayHK")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://qr.alipayplus.com/28166616")?.domain == .payment)
        #expect(IssuerRegistry.matchOfficialURLHost(in: "http://nbcb.cn/pWUD4V")?.canonicalName == "宁波银行")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "http://nbcb.cn/pWUD4V")?.domain == .bank)

        // 2. Settled WeChat Pay receipt card rejected even when listing applied discount, while expiry alert stays allowed.
        let wechatReceipt = """
        【微信订阅号：微信支付】
        标题：已支付¥146.20
        摘要：使用中信银行信用卡(3446)支付¥146.20
        优惠中信10元立减金优惠10.00元
        链接：https://tenpay.wechatpay.cn/cgi-bin/mmpayweb-bin/jumpuserroll?trans_id=4500000609
        """
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "微信支付", text: wechatReceipt) == true)

        let wechatExpiryAlert = """
        【微信订阅号：微信支付】
        标题：有微信支付优惠券即将过期
        摘要：券名称奥乐齐【摇优惠】优惠说明10元满减券 过期时间2026年12月15日
        """
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "微信支付", text: wechatExpiryAlert) == false)

        // 3. URL boundary verification rejects 3B truncated & query-stripped prefixes while accepting exact full URLs.
        let sourceWithFullURL = "详情请见 https://syx6.dmsp.ccb.com/e/ccb_gjb/otbe0IBwk?inviteUserId=67ea9c 以及 https://ccb.com/promo."
        let linkCheck = DeduplicationService.verifyActionEntries(
            [
                ActionEntry(kind: .link, label: "活动链接", value: "https://syx6.dmsp.ccb.com/e/cc"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://syx6.dmsp.ccb.com/e/ccb_gjb/otbe0IBwk"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://syx6.dmsp.ccb.com/e/ccb_gjb/otbe0IBwk?inviteUserId=67ea9c"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://ccb.com/promo")
            ],
            sourceText: sourceWithFullURL,
            ocrText: ""
        )
        #expect(linkCheck.entries[0].verifiedInSource == false)
        #expect(linkCheck.entries[1].verifiedInSource == false)
        #expect(linkCheck.entries[2].verifiedInSource == true)
        #expect(linkCheck.entries[3].verifiedInSource == true)

        // 4. Single-bank co-branded card ("平安车主卡，万事达好一点") promotes from cardNetwork -> issuing bank,
        //    while genuine network-wide offers stay under cardNetwork.
        _ = OfferIntelligenceEngine()
        let settings = AppSettings()
        let pabInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "[1] [附图片]\n[2] 平安车主卡，万事达好一点\n[3] 每个月300-60加油券，可以充中石化",
            sourceKind: .wechat
        )
        let pabFinal = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "monthly",
            recurrenceNote: "每月",
            progressUnitRaw: "cny",
            targetValue: 300,
            tiersSummary: [],
            rewardDescription: "60元加油券",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "车主卡加油满减",
            domainRaw: "card_network",
            issuerRaw: "万事达",
            title: "万事达车主卡每月满300减60加油券",
            benefitSummary: "每月300-60元加油券，可充中石化",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: pabInput,
            ocrText: "",
            settings: settings,
            providerName: "Test"
        )
        #expect(pabFinal.isDeal == true)
        #expect(pabFinal.issuerName == "平安银行")
        #expect(pabFinal.domain == .bank)

        let networkWideInput = DealAnalysisInput(
            sender: "95516",
            text: "【中国银联】所有境内发行银联信用卡境外消费满1000返50元",
            sourceKind: .messages
        )
        let networkWideFinal = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 1000,
            tiersSummary: [],
            rewardDescription: "50元返现",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "银联全网活动",
            domainRaw: "card_network",
            issuerRaw: "中国银联",
            title: "银联境外消费满1000返50元",
            benefitSummary: "满1000返50元",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: networkWideInput,
            ocrText: "",
            settings: settings,
            providerName: "Test"
        )
        #expect(networkWideFinal.issuerName == "中国银联")
        #expect(networkWideFinal.domain == .cardNetwork)

        // 5. OCR line-wrapped truncated URL prefix (`.../e/cc`) is dropped when subsumed by full decoded QR URL.
        let qrWrapInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "建行湘江支行尊享有礼活动",
            imageURLs: [URL(fileURLWithPath: "/tmp/ccb_qr.jpg")],
            sourceKind: .wechat
        )
        let qrWrapFinal = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 600,
            tiersSummary: [],
            rewardDescription: "500元立减金",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "建行消费达标活动",
            domainRaw: "bank",
            issuerRaw: "中国建设银行",
            title: "建行湘江支行尊享有礼",
            benefitSummary: "满600领500元立减金",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: ["https://syx6.dmsp.ccb.com/e/cc"],
            participationGuide: "",
            detectedQRCodes: [
                DetectedQRCode(payload: "https://syx6.dmsp.ccb.com/e/ccb_gjb/j1WuhPwmIepltSpTeONDkw", imagePath: "/tmp/ccb_qr.jpg")
            ],
            input: qrWrapInput,
            ocrText: "活动链接：https://syx6.dmsp.ccb.com/e/cc\nb_gjb/j1WuhPwmIepltSpTeONDkw",
            settings: settings,
            providerName: "Test"
        )
        let linkActions = qrWrapFinal.actionEntries.filter { $0.kind == .link }
        let qrActions = qrWrapFinal.actionEntries.filter { $0.kind == .qrCode }
        #expect(linkActions.isEmpty)
        #expect(qrActions.map(\.value) == ["https://syx6.dmsp.ccb.com/e/ccb_gjb/j1WuhPwmIepltSpTeONDkw"])
    }

    @Test("Completion-reward manual-action detector rescues code/claim notices without touching auto-credited notices or brag posts")
    func completionRewardRecallHardeningGuard() {
        // True completion-with-code & completion-with-manual-claim notices -> true
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "95528",
            sourceText: "【浦发银行】恭喜您已在“8月月月享消费达标”活动中完成目标，获赠50元京东E卡兑换码 SPDB-WIN-2026，请于2026年9月20日前在浦大喜奔App领取。"
        ) == true)
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "95188",
            sourceText: "【支付宝】恭喜您在“8月月月刷”活动中达标档位2，获得15元立减金兑换码 DEMO-8821-K9，请于2026年9月10日前在支付宝卡包兑换。"
        ) == true)
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "95530",
            sourceText: "【中国东方航空】恭喜您在“暑期飞行挑战赛”中已达标，1000东方万里行积分奖励已解锁，请登录东航App权益中心点击领取。"
        ) == true)

        // True auto-credited notices, personal brag posts, and unbranded messages -> false
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "95588",
            sourceText: "【中国工商银行】您参与的“笔笔返”活动已触发5.00元刷卡金返现，预计3个工作日内自动入账至您的信用卡账户，无需任何操作。"
        ) == false)
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "95559",
            sourceText: "【交通银行】您参与的最红星期五返现12.50元已触发，预计5个工作日内自动入账至您的信用卡，无需手动领取。"
        ) == false)
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "玩卡交流群",
            sourceText: "【微信群：玩卡交流群】\n招商银行50元刷卡金已到账，刚才已领取成功美滋滋"
        ) == false)

        // `finalizeResult` bragging guard must never kill a completion-code reward even if the model puts "已到账" in title.
        _ = OfferIntelligenceEngine()
        let completionWithCreditedTitle = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "", recurrenceNote: "",
            progressUnitRaw: "", targetValue: 0, tiersSummary: [], rewardDescription: "",
            payoutTiming: "", isCompletionNotice: true, completedCampaignHint: "8月月月享",
            confidence: 0.95, reason: "", domainRaw: "银行", issuerRaw: "浦发银行",
            title: "浦发8月月月享50元E卡兑换码已到账", benefitSummary: "凭码 SPDB-WIN-2026 领取",
            conditions: [], startTimeRaw: "", expireTimeRaw: "2026-09-20", rawTimeText: "2026年9月20日前",
            codes: ["SPDB-WIN-2026"], links: [], participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(
                sender: "95528",
                text: "【浦发银行】恭喜您已在“8月月月享消费达标”活动中完成目标，获赠50元京东E卡兑换码 SPDB-WIN-2026，请于2026年9月20日前在浦大喜奔App领取。",
                sourceKind: .messages
            ),
            ocrText: "", settings: AppSettings(), providerName: "Test"
        )
        #expect(completionWithCreditedTitle.isDeal == true)
        #expect(completionWithCreditedTitle.isCompletionNotice == true)
    }
}
