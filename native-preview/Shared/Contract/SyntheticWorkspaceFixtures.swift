import DealRadarCore
import Foundation

/// Strictly synthetic in-memory fixtures for the native Mac and iPhone preview shells.
/// Never reads real databases, SMS/WeChat logs, Keychain, CloudKit, or network endpoints.
public enum SyntheticWorkspaceFixtures {
    public static let referenceDate = CivilDate(year: 2026, month: 12, day: 18)

    // MARK: - Stable Synthetic IDs

    public enum HoldingID {
        public static let cmbClassic = "holding-cmb-classic"
        public static let cmbAirline = "holding-cmb-airline"
        public static let bocomPlatinum = "holding-bocom-platinum"
        public static let ccbDragon = "holding-ccb-dragon"
        public static let icbcGold = "holding-icbc-gold"
        public static let cathayAccount = "holding-cathay-account"
        public static let wechatAccount = "holding-wechat-account"
    }

    public enum OfferID {
        public static let market = "offer-bocom-market"
        public static let dining = "offer-cmb-dining"
        public static let trip = "offer-cmb-trip"
        public static let coffee = "offer-ccb-coffee"
        public static let fly = "offer-cathay-fly"
        public static let apply = "offer-icbc-apply"
        public static let winterDining = "offer-cmb-winter-dining"
        public static let winterTravel = "offer-cmb-winter-travel"
    }

    public enum EntitlementID {
        public static let sharedLoungePool = DeterministicUUID.entitlementID(originKey: "synthetic:cmb:lounge-pool:2026")
        public static let classicLoungePool = DeterministicUUID.entitlementID(originKey: "synthetic:cmb:classic-lounge-pool:2026")
        public static let coffeeVoucherA = DeterministicUUID.entitlementID(originKey: "synthetic:ccb:coffee-voucher:a")
        public static let coffeeVoucherB = DeterministicUUID.entitlementID(originKey: "synthetic:ccb:coffee-voucher:b")
        public static let cathayMiles = DeterministicUUID.entitlementID(originKey: "synthetic:cathay:miles")
        public static let independentCinema = DeterministicUUID.entitlementID(originKey: "synthetic:independent:cinema")
    }

    public enum SourceID {
        public static let sharedPoolUsage = "src-receipt-cmb-shared-pool-usage"
        public static let winterEnrollment = "src-receipt-cmb-winter-enrollment"
    }

    public enum ReceiptID {
        public static let sharedPoolUsage = EvidenceGuard.stableFactKey(
            for: sharedPoolFact,
            source: makeSharedPoolReceiptSource()
        )
        public static let winterEnrollment = EvidenceGuard.stableFactKey(
            for: winterEnrollmentFact,
            source: makeWinterEnrollmentReceiptSource()
        )
    }

    public struct OfferDisplayMeta: Hashable, Sendable {
        public let conditionSummary: String
        public let deadlineDisplay: String
        public let periodKey: String
        public let periodDisplay: String
        public let matchedHoldingsSummary: String
        public let eligibilityExplanation: String
    }

    public struct ReceiptDisplayMeta: Hashable, Sendable {
        public let headline: String
        public let receivedDisplay: String
    }

    public struct DisplayCatalog: Sendable {
        public let offerMeta: [String: OfferDisplayMeta]
        public let priorPeriodNotes: [String: PriorPeriodInlineNote]
        public let receiptMeta: [String: ReceiptDisplayMeta]
    }

    public static func makeDisplayCatalog() -> DisplayCatalog {
        DisplayCatalog(
            offerMeta: makeOfferMeta(),
            priorPeriodNotes: [
                OfferID.trip: PriorPeriodInlineNote(
                    periodKey: "2026-11",
                    label: "上期（11 月期）· 2 次接送机资格",
                    statusText: "待发放 · 预计 12/25 前到账"
                )
            ],
            receiptMeta: [
                ReceiptID.sharedPoolUsage: ReceiptDisplayMeta(
                    headline: "招商银行 · 共享权益核销回执",
                    receivedDisplay: "今天 09:15"
                ),
                ReceiptID.winterEnrollment: ReceiptDisplayMeta(
                    headline: "招商银行 · 报名回执待归属",
                    receivedDisplay: "今天 09:42"
                ),
            ]
        )
    }

    /// Seeds strictly synthetic records into an in-memory `DatabaseContainer` using real `DealRadarCore` commands.
    public static func seed(
        offerRepo: OfferRepository,
        walletRepo: WalletRepository,
        sourceRepo: SourceRepository
    ) throws {
        try walletRepo.updateUserProfile(catalogInitialized: true, now: "2026-12-01T00:00:00Z")

        for holding in makeHoldings() {
            try walletRepo.saveHolding(holding, now: "2026-12-01T00:00:00Z")
        }
        for offer in makeOffers() {
            try offerRepo.insertOffer(offer)
        }
        try seedParticipations(into: walletRepo, offers: offerRepo, sources: sourceRepo)
        try walletRepo.grantEntitlements(makeEntitlements(), now: "2026-12-01T00:00:00Z")
        try seedPendingReceipts(offerRepo: offerRepo, sourceRepo: sourceRepo)
    }

    // MARK: - Holdings

    private static func makeHoldings() -> [HoldingRecord] {
        [
            HoldingRecord(
                id: HoldingID.cmbClassic,
                kind: .card,
                institution: "招商银行",
                name: "经典白金卡",
                network: .unionpay,
                tier: .platinum,
                cardType: .credit,
                last4: "6031",
                region: "上海"
            ),
            HoldingRecord(
                id: HoldingID.cmbAirline,
                kind: .card,
                institution: "招商银行",
                name: "航空联名卡",
                network: .visa,
                tier: .platinum,
                cardType: .credit,
                last4: "1859",
                region: "广东"
            ),
            HoldingRecord(
                id: HoldingID.bocomPlatinum,
                kind: .card,
                institution: "交通银行",
                name: "标准白金卡",
                network: .unionpay,
                tier: .platinum,
                cardType: .credit,
                last4: "5208",
                region: "上海"
            ),
            HoldingRecord(
                id: HoldingID.ccbDragon,
                kind: .card,
                institution: "中国建设银行",
                name: "龙卡白金卡",
                network: .unionpay,
                tier: .platinum,
                cardType: .credit,
                last4: "7286",
                region: "北京"
            ),
            // Empty card intentionally retained inline in Wallet.
            HoldingRecord(
                id: HoldingID.icbcGold,
                kind: .card,
                institution: "中国工商银行",
                name: "工银金卡",
                network: .unionpay,
                tier: .gold,
                cardType: .credit,
                last4: "5392"
            ),
            HoldingRecord(
                id: HoldingID.cathayAccount,
                kind: .account,
                institution: "国泰航空",
                name: "亚洲万里通",
                last4: "8816",
                region: "中国香港"
            ),
            HoldingRecord(
                id: HoldingID.wechatAccount,
                kind: .account,
                institution: "微信支付",
                name: "微信支付账户"
            ),
        ]
    }

    // MARK: - Offers

    private static func makeOffers() -> [OfferRecord] {
        [
            OfferRecord(
                id: OfferID.market,
                issuer: "交通银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "交通银行", title: "最红星期五 超市返现"),
                title: "最红星期五 · 超市返现",
                benefit: "满 ¥200 返 10%，最高 ¥30",
                category: .timedDrop,
                audience: .existingCustomer,
                cadence: "每周五 1 次",
                deadline: "2026-12-31",
                path: "买单吧 App → 最红星期五专区",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "交通银行", cardType: .credit, minTier: .platinum)
                    ],
                    exclusions: ["礼品卡、储值与线上订单不计入"]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .manual,
                    enrollmentDeadline: "2026-12-18T12:00:00+08:00",
                    paymentChannel: "指定线下超市",
                    validWeekdays: [5],
                    periodQuota: PeriodQuota(count: 1, period: .weekly),
                    dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, weekdays: [5])
                ),
                entries: [
                    OfferEntry(
                        label: "打开官方报名页（示例）",
                        kind: .url,
                        value: "https://example.invalid/bocom-red-friday",
                        purpose: .enrollment
                    )
                ],
                evidence: [
                    OfferEvidence(
                        sourceId: "src-bocom-1",
                        blockId: "B1",
                        kind: .official,
                        note: "活动至 12 月 31 日，每周五 10:00–12:00 需先报名，当日在指定超市首笔线下消费满 200 元返 10%，单次最高 30 元。",
                        observedAt: "2026-12-18T09:20:00Z"
                    ),
                    OfferEvidence(
                        sourceId: "src-bocom-comm",
                        blockId: "B2",
                        kind: .community,
                        speaker: "群友反馈",
                        note: "部分门店中午后名额较紧，仅供参考，不代表本人报名结果。",
                        observedAt: "2026-12-18T09:35:00Z"
                    ),
                ],
                isFavorite: false,
                publishedAt: "2026-12-18T01:20:00Z"
            ),
            OfferRecord(
                id: OfferID.dining,
                issuer: "招商银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "招商银行", title: "周末餐饮礼遇"),
                title: "周末餐饮礼遇",
                benefit: "餐饮满 ¥100 减 ¥20",
                category: .directDiscount,
                audience: .all,
                cadence: "每周末 1 次",
                deadline: "2026-12-31",
                path: "掌上生活 → 精选餐饮",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum, region: "上海")
                    ],
                    exclusions: ["外卖、礼品卡与储值不参与"]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: EnrollmentMode.none,
                    paymentChannel: "上海指定堂食门店",
                    validWeekdays: [6, 7],
                    periodQuota: PeriodQuota(count: 1, period: .weekly)
                ),
                entries: [
                    OfferEntry(
                        label: "查看适用门店名单（示例）",
                        kind: .url,
                        value: "https://example.invalid/cmb-weekend-dining",
                        purpose: .lookup
                    )
                ],
                evidence: [
                    OfferEvidence(
                        sourceId: "src-cmb-dining",
                        blockId: "B1",
                        kind: .official,
                        note: "本月周末，上海指定餐饮商户使用招行白金主卡单笔实付满 100 元立减 20 元，每周末限 1 次，无需报名。",
                        observedAt: "2026-12-18T00:46:00Z"
                    ),
                    OfferEvidence(
                        sourceId: "src-cmb-dining-comm",
                        blockId: "B2",
                        kind: .community,
                        speaker: "群友反馈",
                        note: "部分门店仅限堂食结账，请以商户说明为准。",
                        observedAt: "2026-12-18T01:10:00Z"
                    ),
                ],
                isFavorite: true,
                publishedAt: "2026-12-18T00:46:00Z"
            ),
            OfferRecord(
                id: OfferID.trip,
                issuer: "招商银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "招商银行", title: "月度出行达标礼"),
                title: "月度出行达标礼",
                benefit: "满 5 笔领 2 次接送机资格",
                category: .taskCampaign,
                audience: .existingCustomer,
                cadence: "每月 1 期",
                deadline: "2026-12-31",
                path: "掌上生活 → 高端出行礼遇",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum)
                    ],
                    exclusions: ["按客户合并统计，多张卡不重复赠送"]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .manual,
                    enrollmentDeadline: "2026-12-31",
                    periodQuota: PeriodQuota(count: 1, period: .monthly),
                    tiers: [
                        SpendTier(
                            threshold: ScaledQuantity(minorUnits: 500, unit: .count),
                            reward: "2 次接送机资格"
                        )
                    ]
                ),
                entries: [
                    OfferEntry(
                        label: "查看活动进度页（示例）",
                        kind: .url,
                        value: "https://example.invalid/cmb-trip-challenge",
                        purpose: .lookup
                    )
                ],
                evidence: [
                    OfferEvidence(
                        sourceId: "src-cmb-trip",
                        blockId: "B1",
                        kind: .official,
                        note: "按客户维度统计，名下多张招行卡不重复计算奖励。报名后当月完成 5 笔满 500 元消费，次年 1 月 10 日前可领取 2 次接送机资格。",
                        observedAt: "2026-12-17T03:08:00Z"
                    )
                ],
                isFavorite: false,
                publishedAt: "2026-12-17T03:08:00Z"
            ),
            OfferRecord(
                id: OfferID.coffee,
                issuer: "中国建设银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "中国建设银行", title: "冬日咖啡礼"),
                title: "冬日咖啡礼",
                benefit: "达标可领 ¥25 咖啡券",
                category: .taskCampaign,
                audience: .existingCustomer,
                cadence: "本期 1 张",
                deadline: "2026-12-19",
                path: "建行生活 → 龙卡权益中心",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "中国建设银行", cardType: .credit, minTier: .platinum)
                    ]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .auto,
                    enrollmentDeadline: "2026-12-19T18:00:00+08:00"
                ),
                entries: [
                    OfferEntry(
                        label: "打开领取页（示例）",
                        kind: .url,
                        value: "https://example.invalid/ccb-winter-coffee",
                        purpose: .claim
                    )
                ],
                evidence: [
                    OfferEvidence(
                        sourceId: "src-ccb-coffee",
                        blockId: "B1",
                        kind: .official,
                        note: "您已获得本期咖啡礼领取资格，请于 12 月 19 日 18:00 前自行领取，到账后可在卡包查看。",
                        observedAt: "2026-12-15T02:10:00Z"
                    )
                ],
                isFavorite: false,
                publishedAt: "2026-12-15T02:10:00Z"
            ),
            OfferRecord(
                id: OfferID.fly,
                issuer: "国泰航空",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "国泰航空", title: "冬季飞行加赠"),
                title: "冬季飞行加赠",
                benefit: "往返最高加赠 3,000 里程",
                category: .pointsBonus,
                audience: .invited,
                cadence: "每人 1 次",
                deadline: "2026-12-22",
                path: "国泰会员中心 → 专属活动",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "国泰航空", audience: .invited)
                    ],
                    hasUnmodeledCondition: true,
                    unknownNotes: ["需核实个人是否收到定向邀请"]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .manual,
                    enrollmentDeadline: "2026-12-22"
                ),
                entries: [
                    OfferEntry(
                        label: "打开活动登记页（示例）",
                        kind: .url,
                        value: "https://example.invalid/cathay-winter-bonus",
                        purpose: .enrollment
                    )
                ],
                evidence: [
                    OfferEvidence(
                        sourceId: "src-cx-fly",
                        blockId: "B1",
                        kind: .official,
                        note: "仅适用于收到本次定向邀请并成功登记的会员，每程加赠 500 至 1,500 里程，不含兑换机票。",
                        observedAt: "2026-12-17T11:35:00Z"
                    )
                ],
                isFavorite: true,
                publishedAt: "2026-12-17T11:35:00Z"
            ),
            OfferRecord(
                id: OfferID.winterDining,
                issuer: "招商银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "招商银行", title: "冬日加赠 餐饮挑战"),
                title: "冬日加赠 · 餐饮挑战",
                benefit: "餐饮满 3 笔加赠 500 积分",
                category: .taskCampaign,
                audience: .existingCustomer,
                cadence: "每项限 1 次",
                deadline: "2026-12-31",
                path: "掌上生活 → 冬日加赠",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum)
                    ]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .manual,
                    enrollmentDeadline: "2026-12-31"
                ),
                evidence: [
                    OfferEvidence(
                        sourceId: "src-cmb-winter-dining",
                        blockId: "B1",
                        kind: .official,
                        note: "12 月 11 日至 31 日，经典白金卡客户单独报名餐饮挑战后，指定餐饮消费满 100 元累计 3 笔，次月加赠 500 积分。",
                        observedAt: "2026-12-11T01:30:00Z"
                    )
                ],
                isFavorite: false,
                publishedAt: "2026-12-11T01:30:00Z"
            ),
            OfferRecord(
                id: OfferID.winterTravel,
                issuer: "招商银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "招商银行", title: "冬日加赠 出行挑战"),
                title: "冬日加赠 · 出行挑战",
                benefit: "出行满 3 笔加赠 500 积分",
                category: .taskCampaign,
                audience: .existingCustomer,
                cadence: "每项限 1 次",
                deadline: "2026-12-31",
                path: "掌上生活 → 冬日加赠",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum)
                    ]
                ),
                planningRules: OfferPlanningRules(
                    enrollmentMode: .manual,
                    enrollmentDeadline: "2026-12-31"
                ),
                evidence: [
                    OfferEvidence(
                        sourceId: "src-cmb-winter-travel",
                        blockId: "B1",
                        kind: .official,
                        note: "12 月 11 日至 31 日，经典白金卡客户单独报名出行挑战后，指定出行消费满 100 元累计 3 笔，次月加赠 500 积分。",
                        observedAt: "2026-12-11T01:10:00Z"
                    )
                ],
                isFavorite: false,
                publishedAt: "2026-12-11T01:10:00Z"
            ),
            OfferRecord(
                id: OfferID.apply,
                issuer: "中国工商银行",
                entityKeys: IssuerRegistry.extractEntityKeys(issuer: "中国工商银行", title: "新户首刷礼"),
                title: "新户首刷礼",
                benefit: "首刷满 ¥99 可领 ¥80 话费券",
                category: .cardApply,
                audience: .newCustomer,
                cadence: "每人 1 次",
                deadline: "2026-12-31",
                path: "工银 e 生活 → 新户礼遇",
                fitPredicate: FitPredicate(
                    clauses: [
                        SingleCardClause(bank: "中国工商银行", audience: .newCustomer)
                    ],
                    exclusions: ["已持有本行信用卡客户不适用"]
                ),
                // Marked ineligible because user already holds ICBC Gold card.
                fitOverride: .ineligible,
                evidence: [
                    OfferEvidence(
                        sourceId: "src-icbc-apply",
                        blockId: "B1",
                        kind: .official,
                        note: "本活动仅限首次申请中国工商银行信用卡的新客户参与。",
                        observedAt: "2026-12-11T06:25:00Z"
                    )
                ],
                isFavorite: false,
                publishedAt: "2026-12-11T06:25:00Z"
            ),
        ]
    }

    // MARK: - Participations

    private static func seedParticipations(into walletRepo: WalletRepository, offers: OfferRepository, sources: SourceRepository) throws {
        func progress(_ id: String, _ kind: DealRadarCore.ProgressKind, _ label: String, at time: String) throws {
            guard let offer = try offers.fetchOffer(id: id) else { throw WriteConflict.inactive }
            let message = try sources.captureSource(.init(id: "progress-" + id, kind: .messages,
                streamKey: "synthetic:messages", receivedAt: time, discoverStatus: .done, rawText: label), now: time)
            let fact = FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: offer.issuer,
                campaignName: offer.title, summary: label, amount: kind == .total ? 1 : nil, unit: kind == .total ? .count : nil,
                progressKind: kind, cutoffDate: String(time.prefix(10)), period: "2026-12")
            _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: message, now: time)
        }

        // Seed oldest -> newest so `offer.trackedAt` reflects newest-added first: [market, trip, coffee].
        try walletRepo.enableTrackingAndReminders(
            offerId: OfferID.coffee,
            periodKey: "2026-12",
            subjectHoldingId: HoldingID.ccbDragon,
            reminderLevel: .normal,
            now: "2026-12-15T03:00:00Z"
        )
        try walletRepo.confirmEnrollment(
            offerId: OfferID.coffee,
            periodKey: "2026-12",
            subjectHoldingId: HoldingID.ccbDragon,
            state: .enrolled,
            now: "2026-12-15T03:01:00Z"
        )
        try progress(OfferID.coffee, .achieved, "已达标 · 待领取 ¥25 咖啡券", at: "2026-12-17T09:00:00Z")

        try walletRepo.enableTrackingAndReminders(
            offerId: OfferID.trip,
            periodKey: "2026-12",
            subjectHoldingId: HoldingID.cmbClassic,
            reminderLevel: .normal,
            now: "2026-12-17T04:00:00Z"
        )
        try walletRepo.confirmEnrollment(
            offerId: OfferID.trip,
            periodKey: "2026-12",
            subjectHoldingId: HoldingID.cmbClassic,
            state: .enrolled,
            now: "2026-12-17T04:01:00Z"
        )
        try progress(OfferID.trip, .total, "官方进度 · 已完成 1 / 5 笔", at: "2026-12-12T10:00:00Z")
        guard let tripAfterOfficial = try walletRepo.fetchParticipation(
            offerId: OfferID.trip, periodKey: "2026-12", subjectHoldingId: HoldingID.cmbClassic
        ) else { throw WriteConflict.inactive }
        try walletRepo.recordManualProgress(
            ProgressSnapshot(
                id: "prog-trip-manual-2",
                label: "手动记录 · 已完成 2 / 5 笔",
                value: ScaledQuantity(minorUnits: 200, unit: .count),
                cutoffDate: CivilDate(year: 2026, month: 12, day: 17),
                origin: .manualMac,
                createdAt: "2026-12-17T14:20:00Z"
            ),
            basedOn: tripAfterOfficial,
            now: "2026-12-17T14:20:00Z"
        )

        // Open manual tracked occurrence ready for in-place confirmation ("记录本期报名").
        try walletRepo.enableTrackingAndReminders(
            offerId: OfferID.market,
            periodKey: "2026-12-18",
            subjectHoldingId: HoldingID.bocomPlatinum,
            reminderLevel: .mustGrab,
            now: "2026-12-18T01:30:00Z"
        )
    }

    // MARK: - Entitlements (Unified Wallet)

    private static func makeEntitlements() -> [EntitlementRecord] {
        [
            // Shared allowance pool repeated under two linked CMB cards, counted ONCE.
            EntitlementRecord(
                id: EntitlementID.sharedLoungePool,
                originKey: "synthetic:cmb:lounge-pool:2026",
                family: .allowancePool,
                issuer: "招商银行",
                title: "龙腾贵宾厅",
                valueDisplay: "两卡共享点数",
                linkedHoldingIds: [HoldingID.cmbClassic, HoldingID.cmbAirline],
                periodKey: "2026",
                expiresAt: "2026-12-31",
                logs: [
                    EntitlementLogEntry(
                        id: "log-pool-checkpoint-1",
                        kind: .balanceCheckpoint,
                        deltaMinorUnits: 600,
                        unit: .points,
                        effectiveAt: "2026-12-01T00:00:00Z",
                        origin: .official,
                        sourceId: "src-pool-init",
                        createdAt: "2026-12-01T00:00:00Z"
                    ),
                    EntitlementLogEntry(
                        id: "log-pool-use-1",
                        kind: .use,
                        deltaMinorUnits: -200,
                        unit: .points,
                        effectiveAt: "2026-12-08T08:30:00Z",
                        origin: .manualMac,
                        createdAt: "2026-12-08T08:30:00Z"
                    ),
                    EntitlementLogEntry(
                        id: "log-pool-use-2",
                        kind: .use,
                        deltaMinorUnits: -50,
                        unit: .points,
                        effectiveAt: "2026-12-14T11:15:00Z",
                        origin: .manualIphone,
                        createdAt: "2026-12-14T11:15:00Z"
                    ),
                ],
                state: .available
            ),
            // Second CMB lounge allowance pool so an unspecified lounge debit genuinely requires Mac confirmation.
            EntitlementRecord(
                id: EntitlementID.classicLoungePool,
                originKey: "synthetic:cmb:classic-lounge-pool:2026",
                family: .allowancePool,
                issuer: "招商银行",
                title: "机场贵宾厅点数",
                valueDisplay: "经典白专属点数",
                linkedHoldingIds: [HoldingID.cmbClassic],
                periodKey: "2026",
                expiresAt: "2027-03-31",
                logs: [
                    EntitlementLogEntry(
                        id: "log-classic-pool-checkpoint-1",
                        kind: .balanceCheckpoint,
                        deltaMinorUnits: 200,
                        unit: .points,
                        effectiveAt: "2026-12-01T00:00:00Z",
                        origin: .official,
                        sourceId: "src-classic-pool-init",
                        createdAt: "2026-12-01T00:00:00Z"
                    ),
                ],
                state: .available
            ),
            // Two independent equal-value vouchers to exercise targeted undo without clobbering peers.
            EntitlementRecord(
                id: EntitlementID.coffeeVoucherA,
                originKey: "synthetic:ccb:coffee-voucher:a",
                family: .voucherInstance,
                issuer: "中国建设银行",
                title: "咖啡立减券（A 券）",
                valueDisplay: "¥25",
                credentialCode: "RF-DEMO-6802-9514",
                linkedHoldingIds: [HoldingID.ccbDragon],
                linkedOfferId: OfferID.coffee,
                periodKey: "2026-12",
                expiresAt: "2026-12-23",
                state: .available
            ),
            EntitlementRecord(
                id: EntitlementID.coffeeVoucherB,
                originKey: "synthetic:ccb:coffee-voucher:b",
                family: .voucherInstance,
                issuer: "中国建设银行",
                title: "咖啡立减券（B 券）",
                valueDisplay: "¥25",
                credentialCode: "RF-DEMO-6802-9528",
                linkedHoldingIds: [HoldingID.ccbDragon],
                linkedOfferId: OfferID.coffee,
                periodKey: "2026-12",
                expiresAt: "2026-12-24",
                state: .available
            ),
            // Airline points/miles account keeping redeemable vs qualifying units independent.
            EntitlementRecord(
                id: EntitlementID.cathayMiles,
                originKey: "synthetic:cathay:miles",
                family: .pointsMilesAccount,
                issuer: "国泰航空",
                title: "亚洲万里通账户",
                valueDisplay: "28,640 里程",
                linkedHoldingIds: [HoldingID.cathayAccount],
                expiresAt: "2026-12-23",
                buckets: [
                    EntitlementBucket(
                        label: "可兑换里程到期批次",
                        quantity: ScaledQuantity(minorUnits: 120_000, unit: .miles),
                        expiresAt: CivilDate(year: 2026, month: 12, day: 23)
                    )
                ],
                airlineMetadata: AirlineMetadata(
                    programName: "亚洲万里通",
                    memberNumber: "8816",
                    eliteTier: "银卡",
                    qualifyingMiles: ScaledQuantity(minorUnits: 1_850_000, unit: .miles),
                    qualifyingSegments: ScaledQuantity(minorUnits: 1_400, unit: .count),
                    lastRefreshedAt: "2026-12-18T08:00:00Z",
                    sessionNeedsReauth: false
                ),
                logs: [
                    EntitlementLogEntry(
                        id: "log-cathay-bal",
                        kind: .balanceCheckpoint,
                        deltaMinorUnits: 2_864_000,
                        unit: .miles,
                        effectiveAt: "2026-12-18T08:00:00Z",
                        origin: .airlineAPI,
                        createdAt: "2026-12-18T08:00:00Z"
                    )
                ],
                state: .available
            ),
            // Unlinked entitlement grouped under "独立权益".
            EntitlementRecord(
                id: EntitlementID.independentCinema,
                originKey: "synthetic:independent:cinema",
                family: .recurringClaimRight,
                issuer: "支付宝",
                title: "周末双人观影立减资格",
                valueDisplay: "立减 ¥25",
                linkedHoldingIds: [],
                expiresAt: "2026-12-22",
                state: .claimable
            ),
        ]
    }

    // MARK: - Mac-Only Synthetic Pending Receipts

    private static let sharedPoolRawText = "【招商银行】您名下贵宾厅权益于 12 月 18 日 09:15 已核销 0.5 点，未注明具体权益池与卡尾号，请核对归属。"

    private static let sharedPoolFact = FactReadItem(
        src: "B1",
        category: .usage,
        polarity: .confirmed,
        issuer: "招商银行",
        campaignName: "贵宾厅",
        summary: "名下贵宾厅权益已核销 0.5 点（未注明具体权益池与卡尾号）",
        amount: 0.5,
        unit: .points,
        cutoffDate: "2026-12-18"
    )

    private static let winterEnrollmentRawText = "【招商银行】您已成功报名 12 月冬日加赠活动。回执未注明具体挑战类别，请选择实际报名的活动。"

    private static let winterEnrollmentFact = FactReadItem(
        src: "B1",
        category: .enrollment,
        polarity: .confirmed,
        issuer: "招商银行",
        campaignName: "12 月冬日加赠",
        summary: "已成功报名 12 月冬日加赠活动（未注明餐饮或出行挑战）",
        period: "2026-12"
    )

    private static func makeSharedPoolReceiptSource() -> SourceRecord {
        SourceRecord(
            id: SourceID.sharedPoolUsage,
            kind: .messages,
            streamKey: "synthetic:messages",
            upstreamId: "synthetic-pool-receipt-1",
            receivedAt: "2026-12-18T01:15:00Z",
            sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done,
            factStatus: .pending,
            rawText: sharedPoolRawText,
            blocks: [SourceBlock(id: "B1", author: "招商银行", text: sharedPoolRawText)],
            createdAt: "2026-12-18T01:15:00Z",
            updatedAt: "2026-12-18T01:15:00Z"
        )
    }

    private static func makeWinterEnrollmentReceiptSource() -> SourceRecord {
        SourceRecord(
            id: SourceID.winterEnrollment,
            kind: .messages,
            streamKey: "synthetic:messages",
            upstreamId: "synthetic-enroll-receipt-1",
            receivedAt: "2026-12-18T01:42:00Z",
            sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done,
            factStatus: .pending,
            rawText: winterEnrollmentRawText,
            blocks: [SourceBlock(id: "B1", author: "招商银行", text: winterEnrollmentRawText)],
            createdAt: "2026-12-18T01:42:00Z",
            updatedAt: "2026-12-18T01:42:00Z"
        )
    }

    private static func seedPendingReceipts(
        offerRepo: OfferRepository,
        sourceRepo: SourceRepository
    ) throws {
        let poolSource = try sourceRepo.captureSource(
            makeSharedPoolReceiptSource(),
            now: "2026-12-18T01:15:00Z"
        )
        let poolCommit = try sourceRepo.commitFacts(
            [.init(fact: sharedPoolFact)],
            source: poolSource,
            now: poolSource.receivedAt
        )
        precondition(
            poolCommit.queued == 1 && poolCommit.applied == 0,
            "Synthetic pool usage receipt must queue through commitFacts."
        )

        guard let winterDining = try offerRepo.fetchOffer(id: OfferID.winterDining),
              let winterTravel = try offerRepo.fetchOffer(id: OfferID.winterTravel) else {
            throw WriteConflict.inactive
        }
        let enrollSource = try sourceRepo.captureSource(
            makeWinterEnrollmentReceiptSource(),
            now: "2026-12-18T01:42:00Z"
        )
        let enrollCommit = try sourceRepo.commitFacts(
            [.init(fact: winterEnrollmentFact, unresolved: [winterDining, winterTravel])],
            source: enrollSource,
            now: enrollSource.receivedAt
        )
        precondition(
            enrollCommit.queued == 1 && enrollCommit.applied == 0,
            "Synthetic enrollment receipt must queue through commitFacts."
        )
    }

    // MARK: - Offer Display Metadata

    private static func makeOfferMeta() -> [String: OfferDisplayMeta] {
        [
            OfferID.market: OfferDisplayMeta(
                conditionSummary: "指定超市 · 白金主卡 · 需每周五单独报名",
                deadlineDisplay: "今天 12:00 报名截止",
                periodKey: "2026-12-18",
                periodDisplay: "12/18 周五场",
                matchedHoldingsSummary: "标准白金卡 · 5208",
                eligibilityExplanation: "你的交通银行标准白金卡符合主卡与等级条件。打开外链不等于报名成功，请在实际报名后手动确认。"
            ),
            OfferID.dining: OfferDisplayMeta(
                conditionSummary: "周末 · 上海指定门店 · 经典白金主卡",
                deadlineDisplay: "12/31 截止",
                periodKey: "2026-12",
                periodDisplay: "12 月期",
                matchedHoldingsSummary: "经典白金卡 · 6031",
                eligibilityExplanation: "经典白金卡符合上海指定门店条件，每周末限 1 次，交易时直接立减。"
            ),
            OfferID.trip: OfferDisplayMeta(
                conditionSummary: "每笔满 ¥500 · 名下两张招行卡共享上限",
                deadlineDisplay: "12/31 达标截止",
                periodKey: "2026-12",
                periodDisplay: "12 月期",
                matchedHoldingsSummary: "经典白金卡等 2 张",
                eligibilityExplanation: "经典白金卡与航空联名卡均符合条件，按客户合并统计，不会重复发放两份奖励。"
            ),
            OfferID.coffee: OfferDisplayMeta(
                conditionSummary: "龙卡持卡人 · 须自行领取",
                deadlineDisplay: "12/19 18:00 领取截止",
                periodKey: "2026-12",
                periodDisplay: "12 月期",
                matchedHoldingsSummary: "龙卡白金卡 · 7286",
                eligibilityExplanation: "你已获得本期咖啡礼领取资格，领取后券面有效期独立计算。"
            ),
            OfferID.fly: OfferDisplayMeta(
                conditionSummary: "指定航线 · 仅限受邀会员",
                deadlineDisplay: "12/22 登记截止",
                periodKey: "2026-W",
                periodDisplay: "冬季活动",
                matchedHoldingsSummary: "亚洲万里通 · 8816（待核实受邀）",
                eligibilityExplanation: "已关联亚洲万里通账户，但当前缺少定向邀请依据，因此保持「待定」。"
            ),
            OfferID.winterDining: OfferDisplayMeta(
                conditionSummary: "经典白金卡 · 每笔满 ¥100 · 需单独报名",
                deadlineDisplay: "12/31 截止",
                periodKey: "2026-12",
                periodDisplay: "12 月期",
                matchedHoldingsSummary: "经典白金卡 · 6031",
                eligibilityExplanation: "经典白金卡符合要求；餐饮挑战与出行挑战需分别报名与统计。"
            ),
            OfferID.winterTravel: OfferDisplayMeta(
                conditionSummary: "经典白金卡 · 每笔满 ¥100 · 需单独报名",
                deadlineDisplay: "12/31 截止",
                periodKey: "2026-12",
                periodDisplay: "12 月期",
                matchedHoldingsSummary: "经典白金卡 · 6031",
                eligibilityExplanation: "经典白金卡符合要求；出行挑战与餐饮挑战需分别报名与统计。"
            ),
            OfferID.apply: OfferDisplayMeta(
                conditionSummary: "仅限新户 · 核卡后 30 天内",
                deadlineDisplay: "12/31 申请截止",
                periodKey: "2026-12",
                periodDisplay: "本期",
                matchedHoldingsSummary: "已持有工银金卡 · 5392",
                eligibilityExplanation: "活动条款明确排除当前已持有本行信用卡的客户。"
            ),
        ]
    }
}
