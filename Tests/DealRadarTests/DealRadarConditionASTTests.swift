import DealRadarAI
import DealRadarCore
import DealRadarDomain
import Foundation
import Testing

@Suite("Structured Campaign Condition AST (OfferRuleSpec & OfferConditionCompiler)")
struct DealRadarConditionASTTests {
    private static let anchorDate = ISO8601DateFormatter().date(from: "2026-08-15T10:00:00+08:00")!

    @Test("OfferRuleSpec round-trips cleanly through JSON Codable with nested ConditionNode AST")
    func offerRuleSpecCodableRoundTrip() throws {
        let spec = OfferRuleSpec(
            schemaVersion: OfferRuleSpec.currentSchemaVersion,
            offerKind: .campaign,
            eligibility: .all([
                .predicate(.cardKind(.credit)),
                .predicate(.cardTier("白金卡")),
                .any([
                    .predicate(.paymentChannel([.wechatPay, .alipay])),
                    .predicate(.paymentChannel([.unionPay, .offlineScan]))
                ]),
                .predicate(.merchant("星巴克")),
                .predicate(.region("上海")),
                .predicate(.timeWindow(TimeWindowConstraint(
                    periodKey: "2026-08",
                    mentionedPeriods: ["2026-08", "2026-09"],
                    weekdays: [5, 6, 7]
                ))),
                .predicate(.requiresEnrollment(channel: "掌上生活")),
                .predicate(.firstTransactionOrNewBind)
            ]),
            goals: [
                GoalClause(
                    metric: .spend,
                    scope: .cumulative,
                    threshold: 5_000,
                    currency: .cny,
                    minPerTx: 5,
                    rewardSummary: "20元刷卡金"
                ),
                GoalClause(
                    metric: .spend,
                    scope: .cumulative,
                    threshold: 20_000,
                    currency: .cny,
                    minPerTx: 5,
                    rewardSummary: "88元刷卡金"
                )
            ],
            voucherTiers: [
                VoucherTierSpec(threshold: 50, discount: 10)
            ],
            caps: [
                CapConstraint(limitCount: 1, maxRewardAmount: nil, periodLabel: "活动期间"),
                CapConstraint(limitCount: nil, maxRewardAmount: 88, periodLabel: "每月")
            ],
            mentionedCurrencies: [.cny]
        )

        #expect(ConditionNode.empty.isEmpty)
        #expect(ConditionNode.empty.flattenedPredicates.isEmpty)
        #expect(spec.eligibility.flattenedPredicates.count == 9)
        #expect(spec.primaryGoal?.threshold == 20_000)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(spec)
        let decoded = try JSONDecoder().decode(OfferRuleSpec.self, from: data)
        #expect(decoded == spec)
    }

    @Test("OfferConditionCompiler extracts multi-condition campaign AST (enrollment, credit card, weekday, channel, minPerTx, goal, cap)")
    func compilesMultiConditionCampaign() throws {
        let text = """
        【招商银行】8月白金卡周五特惠：请在掌上生活报名参与，每周五使用信用卡通过微信支付或支付宝在星巴克单笔满5元，\
        累计消费满5000元赠30元刷卡金，活动期间每人限参与1次，每月最高返现100元。
        """
        let spec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "招商银行",
            title: "8月白金卡周五消费礼",
            benefitSummary: "累计消费满5000元赠30元刷卡金",
            regionScope: "",
            conditions: ["需报名", "每周五有效"],
            periodKey: nil,
            expireDateISO: "2026-08-31",
            fallbackTargetValue: nil,
            fallbackProgressUnit: nil,
            sourceText: text,
            receivedAt: Self.anchorDate
        )

        let predicates = spec.eligibility.flattenedPredicates
        #expect(spec.cardKind == .credit)
        #expect(predicates.contains(.cardTier("白金卡")))
        #expect(predicates.contains(.merchant("星巴克")))
        #expect(predicates.contains(.requiresEnrollment(channel: "掌上生活")))

        let channels = predicates.compactMap { pred -> Set<PaymentChannelKind>? in
            if case .paymentChannel(let set) = pred { return set }
            return nil
        }.first
        #expect(channels?.contains(.wechatPay) == true)
        #expect(channels?.contains(.alipay) == true)

        let timeWindow = predicates.compactMap { pred -> TimeWindowConstraint? in
            if case .timeWindow(let tw) = pred { return tw }
            return nil
        }.first
        #expect(timeWindow?.weekdays == [5])
        #expect(timeWindow?.mentionedPeriods == ["2026-08"])

        let goal = try #require(spec.primaryGoal)
        #expect(goal.metric == .spend)
        #expect(goal.scope == .cumulative)
        #expect(goal.threshold == 5_000)
        #expect(goal.currency == .cny)
        #expect(goal.minPerTx == 5)

        #expect(spec.caps.contains(where: { $0.limitCount == 1 }))
        #expect(spec.caps.contains(where: { $0.maxRewardAmount == 100 }))
    }

    @Test("OfferConditionCompiler extracts multi-tier colloquial spend, English USD, HKD, flight segments, and mileage points")
    func compilesDiverseDeterministicGoalTypes() throws {
        // 1. Colloquial multi-tier without "元" after thresholds (plus WeChat forward header must not leak `.wechatPay`)
        let colloquialSpec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "招商银行",
            title: "招行8月刷卡活动",
            sourceText: "[微信海报转发] 招行8月消费达标活动别忘了报名！刷满5000给20元、刷满20000直接送88元刷卡金。",
            receivedAt: Self.anchorDate
        )
        #expect(colloquialSpec.goals.map(\.threshold) == [5_000, 20_000])
        #expect(colloquialSpec.primaryGoal?.threshold == 20_000)
        #expect(colloquialSpec.primaryGoal?.currency == .cny)
        let hasWeChatLeak = colloquialSpec.eligibility.flattenedPredicates.contains { pred in
            if case .paymentChannel(let set) = pred { return set.contains(.wechatPay) }
            return false
        }
        #expect(!hasWeChatLeak)

        // 2. English USD spend
        let englishUSDSpec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "美国运通",
            title: "Amex Travel Offer",
            sourceText: "Enroll now and spend $800 USD on eligible travel purchases to earn $50 credit.",
            receivedAt: Self.anchorDate
        )
        #expect(englishUSDSpec.primaryGoal?.metric == .spend)
        #expect(englishUSDSpec.primaryGoal?.currency == .usd)
        #expect(englishUSDSpec.primaryGoal?.threshold == 800)

        // 3. HKD spend
        let hkdSpec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "汇丰银行",
            title: "香港签账礼遇",
            sourceText: "香港门店签账满HK$3000返150港元，每人限参与1次。",
            receivedAt: Self.anchorDate
        )
        #expect(hkdSpec.primaryGoal?.metric == .spend)
        #expect(hkdSpec.primaryGoal?.currency == .hkd)
        #expect(hkdSpec.primaryGoal?.threshold == 3_000)
        #expect(hkdSpec.regionScope == "香港")
        #expect(hkdSpec.caps.contains(where: { $0.limitCount == 1 }))

        // 4. Flight segment multi-tier challenge
        let flightSpec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "中国国航",
            title: "暑期飞行挑战赛",
            sourceText: "活动期间实飞满2航段赠2000里程，飞满6航段赠10000里程。",
            receivedAt: Self.anchorDate
        )
        #expect(flightSpec.primaryGoal?.metric == .flightSegment)
        #expect(flightSpec.goals.map(\.threshold) == [2, 6])

        // 5. Mileage points accumulation with 万 multiplier
        let milesSpec = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "中国东方航空",
            title: "里程达标礼",
            sourceText: "活动期间飞行累计满1万里程加赠3000积分。",
            receivedAt: Self.anchorDate
        )
        #expect(milesSpec.primaryGoal?.metric == .mileagePoints)
        #expect(milesSpec.primaryGoal?.threshold == 10_000)
    }

    @Test("firstConflict enforces debit-vs-credit card kind guard")
    func cardKindConflictGuard() {
        let debitCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国建设银行",
            domain: .bank,
            offerKind: .reward,
            title: "建行储蓄卡微信绑卡首刷立减8元",
            benefitSummary: "借记卡首次绑定微信支付满10减8元"
        )
        let targetSpec = OfferConditionCompiler.compile(from: debitCard, receivedAt: Self.anchorDate)
        let creditIncoming = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国建设银行",
            title: "建行龙卡信用卡美团满50减15",
            sourceText: "【中国建设银行】建行龙卡信用卡美团专享：在美团App绑卡支付满50元立减15元。",
            receivedAt: Self.anchorDate
        )

        let conflict = targetSpec.firstConflict(with: creditIncoming)
        #expect(conflict?.kind == .cardKindConflict)
        #expect(conflict?.auditRuleID == "state_guard.card_kind_conflict")

        // Unspecified card kind on incoming must NOT falsely trigger cardKind conflict
        let neutralIncoming = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国建设银行",
            title: "微信绑卡满10减8",
            sourceText: "微信绑卡首刷满10元立减8元",
            receivedAt: Self.anchorDate
        )
        #expect(targetSpec.firstConflict(with: neutralIncoming) == nil)
    }

    @Test("firstConflict enforces cross-region conflict while allowing national and province-city overlap")
    func regionConflictAndOverlapGuard() {
        let shanghaiCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国农业银行",
            domain: .bank,
            offerKind: .reward,
            title: "农行上海地区满100减30",
            benefitSummary: "上海地区商超满100元立减30元",
            regionScope: "上海"
        )
        let shanghaiSpec = OfferConditionCompiler.compile(from: shanghaiCard, receivedAt: Self.anchorDate)

        let beijingSpec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "农行北京地区满100减30",
            regionScope: "北京",
            sourceText: "北京地区餐饮满100元立减30元",
            receivedAt: Self.anchorDate
        )
        let regionConflict = shanghaiSpec.firstConflict(with: beijingSpec)
        #expect(regionConflict?.kind == .regionConflict)
        #expect(regionConflict?.auditRuleID == "state_guard.cross_region_conflict")

        let nationalSpec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "农行全国通用满100减30",
            regionScope: RegionExtractor.nationalScope,
            sourceText: "全国通用商超满100元立减30元",
            receivedAt: Self.anchorDate
        )
        #expect(shanghaiSpec.firstConflict(with: nationalSpec) == nil)
        #expect(nationalSpec.firstConflict(with: shanghaiSpec) == nil)

        let guangdongSpec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "广东地区满100减30",
            regionScope: "广东",
            receivedAt: Self.anchorDate
        )
        let shenzhenSpec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "深圳地区满100减30",
            regionScope: "深圳",
            receivedAt: Self.anchorDate
        )
        #expect(guangdongSpec.firstConflict(with: shenzhenSpec) == nil)
    }

    @Test("firstConflict enforces cross-month period conflict and allows multi-month range overlap (9-10月 matching 10月)")
    func periodConflictAndMultiMonthRangeGuard() {
        let augCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "8月消费达标礼",
            benefitSummary: "8月累计消费满20000元赠88元刷卡金",
            expireDateISO: "2026-08-31"
        )
        let augSpec = OfferConditionCompiler.compile(from: augCard, receivedAt: Self.anchorDate)
        #expect(augSpec.normalizedPeriodKey == "2026-08")

        let sepIncoming = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "招商银行",
            title: "9月消费达标礼",
            sourceText: "【招商银行】9月消费达标礼已开启！累计消费满20000元赠88元刷卡金。",
            receivedAt: Self.anchorDate
        )
        let sepConflict = augSpec.firstConflict(with: sepIncoming)
        #expect(sepConflict?.kind == .periodConflict)
        #expect(sepConflict?.auditRuleID == "state_guard.cross_period_conflict")

        // Multi-month shorthand range `9-10月` covers both 2026-09 and 2026-10
        let octCard = ActiveDealContextCard(
            alias: "D2",
            dealID: UUID(),
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "10月消费达标礼",
            benefitSummary: "累计消费满20000元赠88元刷卡金",
            periodKey: "2026-10"
        )
        let octSpec = OfferConditionCompiler.compile(from: octCard, receivedAt: Self.anchorDate)
        let sepOctRangeIncoming = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "招商银行",
            title: "9-10月消费达标礼",
            sourceText: "【招商银行】9-10月消费达标礼持续进行中，累计消费满20000元赠88元刷卡金。",
            receivedAt: Self.anchorDate
        )
        #expect(sepOctRangeIncoming.effectiveMentionedPeriods == ["2026-09", "2026-10"])
        #expect(octSpec.firstConflict(with: sepOctRangeIncoming) == nil)
        #expect(augSpec.firstConflict(with: sepOctRangeIncoming)?.kind == .periodConflict)
    }

    @Test("firstConflict enforces campaign target tier conflict (5000 vs 20000) and USD vs CNY currency unit mismatch")
    func campaignTargetAndCurrencyMismatchGuards() {
        let tier5kCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国工商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "工行普惠消费满5000返30元",
            benefitSummary: "累计消费满5000元返30元刷卡金"
        )
        let tier5kSpec = OfferConditionCompiler.compile(from: tier5kCard, receivedAt: Self.anchorDate)
        let tier20kIncoming = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "中国工商银行",
            title: "工行白金卡满20000返120元",
            sourceText: "【中国工商银行】白金卡专享消费礼：累计消费满20000元返120元刷卡金。",
            receivedAt: Self.anchorDate
        )
        let tierConflict = tier5kSpec.firstConflict(with: tier20kIncoming)
        #expect(tierConflict?.kind == .campaignTargetConflict)
        #expect(tierConflict?.auditRuleID == "state_guard.conflicting_campaign_target")

        // Live progress broadcast cue suppresses campaign target/period/currency rescue conflicts
        #expect(tier5kSpec.firstConflict(with: tier20kIncoming, incomingHasLiveProgressCue: true) == nil)

        // USD campaign vs CNY instant offer -> currencyUnitMismatch
        let usdCard = ActiveDealContextCard(
            alias: "D2",
            dealID: UUID(),
            issuerName: "中国银行",
            domain: .bank,
            offerKind: .campaign,
            title: "中行境外消费满1000美元返现50美元",
            progressUnit: .usd,
            targetValue: 1_000
        )
        let usdSpec = OfferConditionCompiler.compile(from: usdCard, receivedAt: Self.anchorDate)
        let cnyIncoming = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国银行",
            title: "微信立减金20元",
            sourceText: "【中国银行】微信支付随机立减20元活动来袭！",
            receivedAt: Self.anchorDate
        )
        let currencyConflict = usdSpec.firstConflict(with: cnyIncoming)
        #expect(currencyConflict?.kind == .currencyUnitMismatch)
        #expect(currencyConflict?.auditRuleID == "state_guard.currency_unit_mismatch")

        // USD incoming mentioning both USD and CNY rebate must NOT conflict
        let usdSameIncoming = OfferConditionCompiler.compile(
            offerKind: .campaign,
            issuerName: "中国银行",
            title: "境外消费达标活动",
            sourceText: "【中国银行】境外消费满1000美元即返350元等值刷卡金。",
            receivedAt: Self.anchorDate
        )
        #expect(usdSpec.firstConflict(with: usdSameIncoming) == nil)
    }

    @Test("firstConflict enforces reward instant-voucher tier conflict while allowing matching colloquial tiers")
    func rewardVoucherTierGuard() {
        let deal = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行信用卡微信立减金满50减10",
            benefitSummary: "微信支付满50元立减10元",
            rawText: "【中国银行】中行信用卡微信立减金：满50元立减10元。"
        )
        let target50Spec = OfferConditionCompiler.compile(from: deal, receivedAt: Self.anchorDate)
        #expect(target50Spec.voucherTiers == [VoucherTierSpec(threshold: 50, discount: 10)])

        let incoming100Spec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国银行",
            title: "中行信用卡微信立减金满100减30",
            sourceText: "【中国银行】中秋大额微信立减金：单笔消费满100元立减30元。",
            receivedAt: Self.anchorDate
        )
        let conflict = target50Spec.firstConflict(with: incoming100Spec)
        #expect(conflict?.kind == .rewardVoucherTierConflict)
        #expect(conflict?.auditRuleID == "state_guard.conflicting_reward_voucher_tier")

        // Matching voucher (`满60减20` vs `满60直接减20块`) passes without conflict
        let target60Spec = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国银行",
            title: "微信立减金满60减20",
            benefitSummary: "满60元立减20元",
            receivedAt: Self.anchorDate
        )
        let incoming60Colloquial = OfferConditionCompiler.compile(
            offerKind: .reward,
            issuerName: "中国银行",
            title: "满60减20立减金",
            sourceText: "【中国银行】微信支付满60直接减20块，数量有限！",
            receivedAt: Self.anchorDate
        )
        #expect(incoming60Colloquial.voucherTiers == [VoucherTierSpec(threshold: 60, discount: 20)])
        #expect(target60Spec.firstConflict(with: incoming60Colloquial) == nil)
    }

    @Test("StateTransitionGuardStage allows live progress updates mentioning remaining flight segments without false campaign-target rejection")
    func stateGuardAllowsLiveProgressBroadcastRemainingCount() {
        let targetCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国国航",
            domain: .airline,
            offerKind: .campaign,
            title: "凤凰知音12月飞行挑战赛乘机满3次赠3000里程",
            benefitSummary: "飞满3次赠3000里程",
            periodKey: "2026-12",
            progressUnit: .count,
            currentValue: 1,
            targetValue: 3,
            expireDateISO: "2026-12-31"
        )
        let input = DealAnalysisInput(
            sender: "95583",
            text: "【中国国航】凤凰知音12月飞行挑战赛进度更新：您当前已完成2次有效乘机，再飞1次即可获得3000额外里程奖励。",
            receivedAt: Self.anchorDate
        )
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "", detectedQRCodes: [])
        let guarded = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: targetCard.dealID,
                    targetAlias: "D1",
                    snapshot: OfferProgressSnapshot(kind: .checkpoint, currentValue: 2, targetValue: 3, isCompleted: false, summaryNote: "已完成2次", confidence: 0.95)
                ),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.95,
                providerName: "Test"
            ),
            input: input,
            facts: facts,
            activeDeals: [targetCard]
        )
        #expect(guarded.decision.actionKind == .progressUpdate)
    }

    @Test("Phase B persistence: DealRepository persists ruleSpec & user-authoritative enrollmentCompleted across SQLite, modelEpoch replay, and remote event sync")
    func phaseBRuleSpecPersistenceChecklistAndReplay() async throws {
        let dirA = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-ast-phaseb-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-ast-phaseb-b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let repoA = try DealRepository(databaseURL: dirA.appendingPathComponent("a.sqlite"))
        let repoB = try DealRepository(databaseURL: dirB.appendingPathComponent("b.sqlite"))

        // 1. Ingesting a deal auto-compiles & persists `ruleSpec` into SQLite v14 + `domain_events`.
        let deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .weekly,
                progressUnit: .cny,
                targetValue: 100,
                rewardDescription: "5%刷卡金最高25元"
            ),
            issuerName: "交通银行",
            domain: .bank,
            title: "交行最红星期五每周五满100返5%",
            benefitSummary: "信用卡每周五微信支付单笔满100元返5%刷卡金，每周封顶25元",
            regionScope: "上海",
            conditions: ["需在买单吧App提前报名", "仅限信用卡主卡"],
            rawText: "【交通银行】上海地区信用卡每周五在微信支付单笔满100元返5%刷卡金，每周封顶25元，需在买单吧App报名。"
        )
        let (saved, _) = try await repoA.upsertLocalDeal(deal, origin: .localIngestion)
        let persistedSpec = try #require(saved.ruleSpec)
        #expect(persistedSpec.requiresEnrollment == true)
        #expect(persistedSpec.enrollmentChannel == "买单吧")
        #expect(saved.enrollmentCompleted == false)
        let chips = persistedSpec.displayChips()
        #expect(chips.contains(where: { $0.label.contains("信用卡") }))
        #expect(chips.contains(where: { $0.label.contains("每周五") }))
        #expect(chips.contains(where: { $0.label.contains("上海") }))

        // 2. User checks off prerequisite enrollment via DealMutationCoordinator -> locked as userAuthoritative!
        let coordinator = DealMutationCoordinator(repository: repoA)
        let checked = try #require(await coordinator.setEnrollmentCompleted(dealID: saved.id, isCompleted: true))
        #expect(checked.enrollmentCompleted == true)
        #expect((try await repoA.verifyDealEventProjection(dealID: saved.id)).isExactMatch == true)

        // 3. Re-ingesting with newer AI model (modelEpoch: 2) upgrades unlocked fields/ruleSpec
        //    WITHOUT ever resetting user's `enrollmentCompleted = true`!
        var upgraded = saved
        upgraded.enrollmentCompleted = false
        upgraded.benefitSummary = "升级摘要：信用卡每周五微信支付单笔满100元享5%返现（封顶25元）"
        let (replayed, _) = try await repoA.reingestDealWithNewerModel(upgraded, modelEpoch: 2)
        #expect(replayed.enrollmentCompleted == true)
        #expect(replayed.benefitSummary.hasPrefix("升级摘要："))

        // 4. Remote event stream replicates both compiled `ruleSpec` and `enrollmentCompleted = true` to Device B!
        let events = try await repoA.loadDomainEvents(afterHLC: nil, limit: 100)
        _ = try await repoB.appendAndMaterializeRemoteDomainEvents(events)
        let onB = try #require(await repoB.loadDeal(id: saved.id))
        #expect(onB.enrollmentCompleted == true)
        #expect(onB.ruleSpec?.requiresEnrollment == true)
        #expect(onB.ruleSpec?.enrollmentChannel == "买单吧")
    }

    @Test("Phase C transaction matching: Condition AST filters weekday, cardKind, channel, minPerTx, and holds unchecked enrollment as pendingConfirm without manual autoMatchRules")
    func phaseCASTPoweredTransactionMatching() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-08-14 is Friday; 2026-08-13 is Thursday
        let friday = ISO8601DateFormatter().date(from: "2026-08-14T12:00:00+08:00")!
        let thursday = ISO8601DateFormatter().date(from: "2026-08-13T12:00:00+08:00")!
        let periodKey = CampaignCalendar.periodKey(for: .weekly, date: friday, timeZoneID: "Asia/Shanghai")

        // Campaign has NO manual `autoMatchRules` — all constraints come purely from compiled `OfferRuleSpec` AST!
        var deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .weekly,
                timezoneID: "Asia/Shanghai",
                progressUnit: .cny,
                targetValue: 500,
                rewardDescription: "25元刷卡金",
                periodKey: periodKey
            ),
            issuerName: "交通银行",
            domain: .bank,
            title: "交行最红星期五每周五微信满100返5%",
            benefitSummary: "信用卡每周五微信支付单笔满100元返5%",
            expireTime: friday.addingTimeInterval(30 * 86_400),
            rawText: "【交通银行】每周五使用交行信用卡微信支付单笔满100元返5%刷卡金，需在买单吧报名。",
            discoveredAt: thursday
        )

        func makeTxn(time: Date, amount: Double, cardKind: CardKind, channel: PaymentChannel, msgID: String) -> TransactionEvent {
            TransactionEvent(
                issuerName: "交通银行",
                cardLast4: "3456",
                cardKind: cardKind,
                transactionTime: time,
                amount: amount,
                currency: "CNY",
                direction: .debit,
                channel: channel,
                merchantName: "沃尔玛",
                sourceMessageID: msgID,
                dedupHash: msgID,
                sanitizedSnippet: "交行消费",
                confidence: 0.96
            )
        }

        // 1. Thursday transaction -> rejected by AST Friday weekday predicate
        let thuMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: thursday, amount: 150, cardKind: .credit, channel: .wechatPay, msgID: "t-thu"),
            against: [deal],
            mode: .autoApply
        )
        #expect(thuMatches.isEmpty)

        // 2. Friday debit-card transaction -> rejected by AST credit-only predicate
        let debitMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: friday, amount: 150, cardKind: .debit, channel: .wechatPay, msgID: "t-debit"),
            against: [deal],
            mode: .autoApply
        )
        #expect(debitMatches.isEmpty)

        // 3. Friday Alipay transaction -> rejected by AST WeChat-Pay-only predicate
        let alipayMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: friday, amount: 150, cardKind: .credit, channel: .alipay, msgID: "t-alipay"),
            against: [deal],
            mode: .autoApply
        )
        #expect(alipayMatches.isEmpty)

        // 4. Friday 50 CNY transaction -> rejected by AST minPerTx (100 CNY) predicate
        let belowMinMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: friday, amount: 50, cardKind: .credit, channel: .wechatPay, msgID: "t-min"),
            against: [deal],
            mode: .autoApply
        )
        #expect(belowMinMatches.isEmpty)

        // 5. Qualifying Friday credit WeChat 150 CNY transaction while enrollment unchecked -> matched as .pendingConfirm
        let uncheckedMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: friday, amount: 150, cardKind: .credit, channel: .wechatPay, msgID: "t-ok-1"),
            against: [deal],
            mode: .autoApply
        )
        #expect(uncheckedMatches.count == 1)
        #expect(uncheckedMatches[0].recommendedStatus == .pendingConfirm)
        #expect(uncheckedMatches[0].reason.contains("报名"))

        // 6. Once user checks off `enrollmentCompleted = true`, identical transaction auto-applies cleanly!
        deal.enrollmentCompleted = true
        let enrolledMatches = TransactionCampaignMatcher.match(
            transaction: makeTxn(time: friday, amount: 150, cardKind: .credit, channel: .wechatPay, msgID: "t-ok-2"),
            against: [deal],
            mode: .autoApply
        )
        #expect(enrolledMatches.count == 1)
        #expect(enrolledMatches[0].recommendedStatus == .applied)
    }

    @Test("Phase C reminder planner: schedules expiry, repeating weekday-window, and enrollment reminders, cancelling enrollment reminder once checked")
    func phaseCReminderPlannerSchedulesAndCancelsEnrollment() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = ISO8601DateFormatter().date(from: "2026-08-13T14:00:00+08:00")!
        let expire = now.addingTimeInterval(10 * 86_400)

        var deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .weekly, progressUnit: .cny, targetValue: 100, rewardDescription: "返25元"),
            issuerName: "交通银行",
            domain: .bank,
            title: "最红星期五每周五满100返5%",
            benefitSummary: "每周五满100返5%封顶25元",
            expireTime: expire,
            rawText: "【交通银行】每周五单笔满100元返5%，需在买单吧报名。",
            discoveredAt: now
        )

        let plannedBefore = OfferReminderPlanner.planReminders(
            for: deal,
            expiryLeadHours: 24,
            now: now,
            calendar: calendar
        )
        #expect(plannedBefore.contains(where: { $0.kind == .expiry }))
        #expect(plannedBefore.contains(where: {
            $0.kind == .weekdayWindow && $0.trigger == .weekly(foundationWeekday: 6, hour: 9, minute: 0)
        }))
        #expect(plannedBefore.contains(where: {
            $0.kind == .enrollmentPrerequisite && $0.body.contains("买单吧")
        }))

        // Checking off enrollment drops ONLY the prerequisite enrollment reminder!
        deal.enrollmentCompleted = true
        let plannedAfter = OfferReminderPlanner.planReminders(
            for: deal,
            expiryLeadHours: 24,
            now: now,
            calendar: calendar
        )
        #expect(plannedAfter.contains(where: { $0.kind == .expiry }))
        #expect(plannedAfter.contains(where: { $0.kind == .weekdayWindow }))
        #expect(!plannedAfter.contains(where: { $0.kind == .enrollmentPrerequisite }))
    }
}
