import Foundation
import Testing
@testable import DealRadarCore

@Suite("Kernel Alignment (M2, M4, M5, M7, M8, M9) & Consumed Message Log")
struct KernelAlignmentAndConsumedLogTests {
    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

    private func iso(_ value: String) throws -> Date {
        try #require(ISO8601Timestamp.date(from: value))
    }

    // MARK: - M2: PendingActionPlanner Section 4 (activeProgress, Uncounted)

    @Test("M2: Active progress snapshots appear in Section 4 without affecting badgeCount or notifications")
    func activeProgressSectionIsUncounted() throws {
        let now = try iso("2026-12-16T02:00:00Z") // 2026-12-16 10:00 CST

        let activeOffer = OfferRecord(
            id: "o-m2-active",
            issuer: "招商银行",
            title: "12月满额达标礼",
            benefit: "满10000返100",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-20",
                tiers: [
                    SpendTier(threshold: ScaledQuantity(decimal: 10_000, unit: .cny), reward: "返100元")
                ]
            )
        )
        let stoppedOffer = OfferRecord(
            id: "o-m2-stopped",
            issuer: "工商银行",
            title: "已停追活动",
            benefit: "返30元",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackingState: .explicitStopped
        )
        let deletedOffer = OfferRecord(
            id: "o-m2-deleted",
            issuer: "建设银行",
            title: "回收站活动",
            benefit: "返20元",
            category: .taskCampaign,
            deadline: "2026-12-31",
            deletedAt: "2026-12-15T00:00:00Z"
        )

        let activePart = ParticipationRecord(
            offerId: activeOffer.id,
            periodKey: "2026-12",
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            reminderLevel: .off,
            logs: [
                ProgressSnapshot(
                    id: "snap-older",
                    label: "累计消费",
                    value: ScaledQuantity(decimal: 3_000, unit: .cny),
                    cutoffDate: CivilDate(year: 2026, month: 12, day: 10),
                    origin: .official,
                    createdAt: "2026-12-10T08:00:00Z"
                ),
                ProgressSnapshot(
                    id: "snap-latest",
                    label: "累计消费",
                    value: ScaledQuantity(decimal: 6_500, unit: .cny),
                    cutoffDate: CivilDate(year: 2026, month: 12, day: 15),
                    origin: .manualMac,
                    createdAt: "2026-12-15T08:00:00Z"
                ),
                ProgressSnapshot(
                    id: "snap-deleted",
                    label: "误录进度",
                    value: ScaledQuantity(decimal: 9_999, unit: .cny),
                    cutoffDate: CivilDate(year: 2026, month: 12, day: 16),
                    origin: .manualMac,
                    createdAt: "2026-12-16T01:00:00Z",
                    deletedAt: "2026-12-16T01:30:00Z"
                ),
            ]
        )
        let skippedPart = ParticipationRecord(
            offerId: activeOffer.id,
            periodKey: "2026-11",
            enrollmentState: .skipped,
            trackingEnabled: true,
            logs: [ProgressSnapshot(label: "旧进度", value: ScaledQuantity(decimal: 500, unit: .cny), origin: .manualMac)]
        )
        let untrackedPart = ParticipationRecord(
            offerId: activeOffer.id,
            periodKey: "2026-10",
            enrollmentState: .notEnrolled,
            trackingEnabled: false,
            logs: [ProgressSnapshot(label: "未跟踪进度", value: ScaledQuantity(decimal: 200, unit: .cny), origin: .manualMac)]
        )
        let stoppedPart = ParticipationRecord(
            offerId: stoppedOffer.id,
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            logs: [ProgressSnapshot(label: "停追进度", value: ScaledQuantity(decimal: 1_000, unit: .cny), origin: .manualMac)]
        )
        let deletedPart = ParticipationRecord(
            offerId: deletedOffer.id,
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            logs: [ProgressSnapshot(label: "已删进度", value: ScaledQuantity(decimal: 800, unit: .cny), origin: .manualMac)]
        )

        let summary = PendingActionPlanner.plan(
            offers: [activeOffer, stoppedOffer, deletedOffer],
            participations: [activePart, skippedPart, untrackedPart, stoppedPart, deletedPart],
            entitlements: [],
            now: now,
            windowDays: 7,
            localTimeZone: shanghaiTZ
        )

        #expect(summary.badgeCount == 1)
        #expect(summary.actionableItems.count == 1)
        #expect(summary.actionableItems.first?.section == .trackedDeadlinesAndDrops)

        let progressItems = summary.items(in: .activeProgress)
        #expect(progressItems.count == 1)
        let progress = try #require(progressItems.first)
        #expect(!progress.section.countsTowardBadge)
        #expect(progress.identity == .activeProgress(participationID: activePart.id))
        #expect(progress.identity.stableID == "progress:\(activePart.id)")
        #expect(progress.targetRecordID == activePart.id)
        #expect(progress.title == "招商银行 · 12月满额达标礼")
        #expect(progress.detail.contains("¥6500"))
        #expect(progress.detail.contains("¥10000"))
        #expect(progress.detail.contains("2026-12-15"))
        #expect(!progress.detail.contains("9999"))
        #expect(progress.localDate == CivilDate(year: 2026, month: 12, day: 16))
        #expect(progress.exactTime == nil)
        #expect(!progress.isMuted)
        #expect(!progress.remindersEnabled)

        // Never schedules an OS notification for activeProgress identity.
        #expect(
            ScheduledReminder(
                eventIdentity: .activeProgress(participationID: activePart.id),
                offsetLabel: "at",
                title: "T",
                body: "B",
                fireDate: now
            ) == nil
        )
    }

    // MARK: - M4: LocalSearchEngine Multi-Entity Indexing

    @Test("M4: LocalSearchEngine indexes Offers, Tracking, Entitlements, and Holdings with Pinyin, synonyms, and issuer tokens")
    func multiEntityWorkspaceSearch() throws {
        let now = try iso("2026-12-16T02:00:00Z")

        let cmbHolding = HoldingRecord(
            id: "h-cmb-plat",
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8888"
        )
        let spdbHolding = HoldingRecord(
            id: "h-spdb-ae",
            kind: .card,
            institution: "浦发银行",
            name: "AE白金卡",
            network: .amex,
            tier: .platinum,
            cardType: .credit,
            last4: "1234"
        )
        let inactiveHolding = HoldingRecord(
            id: "h-inactive",
            kind: .card,
            institution: "招商银行",
            name: "已注销龙腾卡",
            active: false
        )

        let cmbOffer = OfferRecord(
            id: "o-m4-cmb",
            issuer: "招商银行",
            title: "龙腾机场休息室达标礼",
            benefit: "满额送2点龙腾",
            category: .taskCampaign,
            deadline: "2026-12-31",
            publishedAt: "2026-12-10T00:00:00Z"
        )
        let spdbOffer = OfferRecord(
            id: "o-m4-spdb",
            issuer: "浦发银行",
            title: "餐饮满减活动",
            benefit: "满100减20",
            category: .directDiscount,
            deadline: "2026-12-31",
            publishedAt: "2026-12-11T00:00:00Z"
        )

        let cmbPart = ParticipationRecord(
            offerId: cmbOffer.id,
            periodKey: "2026-12",
            subjectHoldingId: cmbHolding.id,
            enrollmentState: .enrolled,
            trackingEnabled: true,
            logs: [ProgressSnapshot(label: "已完成机场休息室消费", origin: .manualMac)]
        )
        let spdbPart = ParticipationRecord(
            offerId: spdbOffer.id,
            periodKey: "2026-12",
            subjectHoldingId: spdbHolding.id,
            enrollmentState: .notEnrolled,
            trackingEnabled: true
        )

        let cmbPool = EntitlementRecord(
            id: "e-m4-cmb-lounge",
            family: .allowancePool,
            issuer: "招商银行",
            title: "龙腾出行点数",
            valueDisplay: "6点",
            linkedHoldingIds: [cmbHolding.id],
            expiresAt: "2026-12-31"
        )
        let spdbVoucher = EntitlementRecord(
            id: "e-m4-spdb-coffee",
            family: .voucherInstance,
            issuer: "浦发银行",
            title: "星巴克大杯券",
            valueDisplay: "1张",
            linkedHoldingIds: [spdbHolding.id],
            expiresAt: "2026-12-25"
        )

        let engine = LocalSearchEngine()
        engine.rebuildWorkspace(
            offers: [cmbOffer, spdbOffer],
            participations: [cmbPart, spdbPart],
            entitlements: [cmbPool, spdbVoucher],
            holdings: [cmbHolding, spdbHolding, inactiveHolding]
        )

        // 1. Domain synonym + Traditional Chinese query ("貴賓廳") matches "龙腾" / "休息室" across Offers, Tracking, and Entitlements.
        let loungeResults = engine.searchWorkspace(query: "貴賓廳", scope: .global, now: now)
        #expect(loungeResults.offers.map(\.offer.id) == [cmbOffer.id])
        #expect(loungeResults.tracking.map(\.participation.id) == [cmbPart.id])
        #expect(loungeResults.entitlements.map(\.entitlement.id) == [cmbPool.id])
        #expect(loungeResults.holdings.isEmpty)
        #expect(loungeResults.totalCount == 3)
        #expect(!loungeResults.isEmpty)

        // 2. ASCII Pinyin query ("zhaohang") matches all 4 active CMB entities and excludes inactive holding.
        let pinyinResults = engine.searchWorkspace(query: "zhaohang", scope: .global, now: now)
        #expect(pinyinResults.offers.map(\.offer.id) == [cmbOffer.id])
        #expect(pinyinResults.tracking.map(\.participation.id) == [cmbPart.id])
        #expect(pinyinResults.entitlements.map(\.entitlement.id) == [cmbPool.id])
        #expect(pinyinResults.holdings.map(\.holding.id) == [cmbHolding.id])

        // 3. `.issuer(...)` token filters all 4 entities cleanly.
        let spdbFiltered = engine.searchWorkspace(
            query: "",
            tokens: [.issuer("浦发")],
            scope: .global,
            now: now
        )
        #expect(spdbFiltered.offers.map(\.offer.id) == [spdbOffer.id])
        #expect(spdbFiltered.tracking.map(\.participation.id) == [spdbPart.id])
        #expect(spdbFiltered.entitlements.map(\.entitlement.id) == [spdbVoucher.id])
        #expect(spdbFiltered.holdings.map(\.holding.id) == [spdbHolding.id])

        // 4. Holding last4 / tier search works directly.
        let cardLookup = engine.searchWorkspace(query: "8888", scope: .global, now: now)
        #expect(cardLookup.holdings.map(\.holding.id) == [cmbHolding.id])
    }

    // MARK: - M5 & M8①: Manual '+' Offers in Discovery, Series Ignore Filtering, and Favorites Rules

    @Test("M5/M8: Manual offers are directly visible in Discovery, ignored series are hidden in Discovery, and Favorites hide ended offers")
    func manualVisibilitySeriesIgnoreAndFavorites() throws {
        let now = try iso("2026-12-16T02:00:00Z")
        let cmbHolding = HoldingRecord(
            id: "h-cmb",
            kind: .card,
            institution: "招商银行",
            name: "经典白",
            cardType: .credit
        )

        // Manual offer for an unheld bank -> directly visible in default Discovery.
        let manualOffer = OfferRecord(
            id: "o-manual",
            issuer: "中信银行",
            title: "手动添加9分享兑",
            benefit: "兑星巴克",
            category: .taskCampaign,
            deadline: "2026-12-31",
            isManual: true
        )
        // Non-manual offer for an unheld bank -> NOT visible in default Discovery.
        let unheldOffer = OfferRecord(
            id: "o-unheld",
            issuer: "中信银行",
            title: "自动抓取9分享兑",
            benefit: "兑星巴克",
            category: .taskCampaign,
            deadline: "2026-12-31",
            isManual: false
        )
        // Held bank offer with explicit seriesKey -> hidden in Discovery when series is ignored.
        let seriesOffer = OfferRecord(
            id: "o-series",
            issuer: "招商银行",
            title: "每周三5折美食",
            benefit: "周三五折券",
            category: .timedDrop,
            deadline: "2026-12-31",
            seriesKey: "cmb::wednesday-50off"
        )
        // Favorited ineligible active offer vs favorited ended offer.
        let favIneligibleActive = OfferRecord(
            id: "o-fav-inelig",
            issuer: "招商银行",
            title: "仅限黑金卡专享",
            benefit: "送酒店一晚",
            category: .taskCampaign,
            deadline: "2026-12-31",
            fitOverride: .ineligible,
            isFavorite: true
        )
        let favEnded = OfferRecord(
            id: "o-fav-ended",
            issuer: "招商银行",
            title: "双11已结束活动",
            benefit: "返100元",
            category: .taskCampaign,
            deadline: "2026-11-11",
            isFavorite: true
        )

        #expect(OfferVisibility.includes(manualOffer, scope: .discovery, holdings: [], catalogInitialized: true, now: now))
        #expect(!OfferVisibility.includes(unheldOffer, scope: .discovery, holdings: [], catalogInitialized: true, now: now))

        // Series ignore hides in Discovery (both OfferVisibility and LocalSearchEngine) without hiding in Global.
        let ignored: Set<String> = [seriesOffer.effectiveSeriesKey, manualOffer.effectiveSeriesKey]
        #expect(seriesOffer.effectiveSeriesKey == "cmb::wednesday-50off")
        #expect(manualOffer.effectiveSeriesKey == "\(IssuerRegistry.canonicalKey(for: "中信银行"))::手动添加9分享兑")
        #expect(OfferVisibility.includes(seriesOffer, scope: .discovery, holdings: [cmbHolding], catalogInitialized: true, now: now))
        #expect(!OfferVisibility.includes(seriesOffer, scope: .discovery, holdings: [cmbHolding], catalogInitialized: true, ignoredSeriesKeys: ignored, now: now))
        #expect(!OfferVisibility.includes(manualOffer, scope: .discovery, holdings: [cmbHolding], catalogInitialized: true, ignoredSeriesKeys: ignored, now: now))
        #expect(OfferVisibility.includes(seriesOffer, scope: .global, holdings: [cmbHolding], catalogInitialized: true, ignoredSeriesKeys: ignored, now: now))

        let searchEngine = LocalSearchEngine(offers: [seriesOffer, manualOffer])
        let discHits = searchEngine.search(
            query: "",
            scope: .discovery,
            holdings: [cmbHolding],
            catalogInitialized: true,
            ignoredSeriesKeys: ignored,
            now: now
        )
        #expect(discHits.isEmpty)

        // Favorites retain active ineligible offers and hide ended offers.
        #expect(OfferVisibility.includes(favIneligibleActive, scope: .favorites, holdings: [cmbHolding], catalogInitialized: true, now: now))
        #expect(!OfferVisibility.includes(favEnded, scope: .favorites, holdings: [cmbHolding], catalogInitialized: true, now: now))

        // Persistence in WalletRepository (user_profile.ignored_series_json).
        let container = try DatabaseContainer(inMemory: true)
        let walletRepo = WalletRepository(container: container)
        #expect(try walletRepo.fetchIgnoredSeries().isEmpty)
        try walletRepo.ignoreSeries(key: "  cmb::wednesday-50off  ", now: "2026-12-16T02:00:00Z")
        try walletRepo.ignoreSeries(key: "   ", now: "2026-12-16T02:01:00Z")
        try walletRepo.ignoreSeries(key: "cmb::wednesday-50off", now: "2026-12-16T02:02:00Z")
        #expect(try walletRepo.fetchIgnoredSeries() == ["cmb::wednesday-50off"])
        try walletRepo.unignoreSeries(key: "cmb::wednesday-50off", now: "2026-12-16T02:03:00Z")
        #expect(try walletRepo.fetchIgnoredSeries().isEmpty)
    }

    // MARK: - M7: CalendarPlanner.trackingWorkspace Linked Claim Deadlines & Estimated Payouts

    @Test("M7: trackingWorkspace projects linked claim deadlines and informational estimated payouts without scheduling reminders")
    func trackingWorkspaceClaimDeadlinesAndEstimatedPayouts() throws {
        let now = try iso("2026-12-10T02:00:00Z")

        let trackedOffer = OfferRecord(
            id: "o-m7-tracked",
            issuer: "招商银行",
            title: "12月消费达标",
            benefit: "满额送刷卡金",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackedAt: "2026-12-01T00:00:00Z",
            trackingState: .explicitTracked
        )
        let part = ParticipationRecord(
            offerId: trackedOffer.id,
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            reminderLevel: .normal
        )

        let linkedClaim = EntitlementRecord(
            id: "e-m7-claim-linked",
            family: .voucherInstance,
            issuer: "招商银行",
            title: "50元立减金待领取",
            valueDisplay: "¥50",
            linkedOfferId: trackedOffer.id,
            linkedParticipationId: part.id,
            periodKey: "2026-12",
            expiresAt: "2026-12-18",
            state: .claimable
        )
        let unlinkedClaim = EntitlementRecord(
            id: "e-m7-claim-unlinked",
            family: .voucherInstance,
            issuer: "交通银行",
            title: "无关待领取券",
            valueDisplay: "¥20",
            expiresAt: "2026-12-19",
            state: .claimable
        )
        let linkedPromisedEstimated = EntitlementRecord(
            id: "e-m7-est-linked",
            family: .voucherInstance,
            issuer: "招商银行",
            title: "100元刷卡金预计入账",
            valueDisplay: "¥100",
            linkedOfferId: trackedOffer.id,
            periodKey: "2026-12",
            rewardMetadata: RewardMetadata(estimatedPayoutDate: "2026-12-26"),
            state: .promised
        )
        let unlinkedPromisedEstimated = EntitlementRecord(
            id: "e-m7-est-unlinked",
            family: .voucherInstance,
            issuer: "广发银行",
            title: "无关预计发放",
            valueDisplay: "¥30",
            rewardMetadata: RewardMetadata(estimatedPayoutDate: "2026-12-27"),
            state: .promised
        )

        let allEnts = [linkedClaim, unlinkedClaim, linkedPromisedEstimated, unlinkedPromisedEstimated]

        let events = CalendarPlanner.planCalendarEvents(
            offers: [trackedOffer],
            participations: [part],
            entitlements: allEnts,
            year: 2026,
            month: 12,
            localTimeZone: shanghaiTZ,
            options: .trackingWorkspace
        )

        let claimEvent = try #require(events.first { $0.identity == .walletExpiry(entitlementID: linkedClaim.id) })
        #expect(claimEvent.subtitle == "领取截止")
        #expect(claimEvent.localDate == CivilDate(year: 2026, month: 12, day: 18))
        #expect(!claimEvent.isInformational)
        #expect(claimEvent.remindersEnabled)

        let estEvent = try #require(events.first { $0.identity == .estimatedPayout(entitlementID: linkedPromisedEstimated.id) })
        #expect(estEvent.identity.stableID == "est_payout:\(linkedPromisedEstimated.id)")
        #expect(estEvent.subtitle == "预计发放 · 仅供参考")
        #expect(estEvent.localDate == CivilDate(year: 2026, month: 12, day: 26))
        #expect(estEvent.isInformational)
        #expect(!estEvent.remindersEnabled)

        // Unlinked entitlements are excluded from trackingWorkspace.
        #expect(!events.contains { $0.targetRecordID == unlinkedClaim.id })
        #expect(!events.contains { $0.targetRecordID == unlinkedPromisedEstimated.id })

        // `.all` does not duplicate `.walletExpiry` and includes estimated payouts across all entitlements.
        let allEvents = CalendarPlanner.planCalendarEvents(
            offers: [trackedOffer],
            participations: [part],
            entitlements: allEnts,
            year: 2026,
            month: 12,
            localTimeZone: shanghaiTZ,
            options: .all
        )
        #expect(allEvents.filter { $0.identity == .walletExpiry(entitlementID: linkedClaim.id) }.count == 1)
        #expect(allEvents.contains { $0.identity == .estimatedPayout(entitlementID: linkedPromisedEstimated.id) })
        #expect(allEvents.contains { $0.identity == .estimatedPayout(entitlementID: unlinkedPromisedEstimated.id) })

        // Estimated payout NEVER schedules reminders or increments pending badge count.
        let estReminders = CalendarPlanner.planReminders(
            offers: [],
            participations: [],
            entitlements: [linkedPromisedEstimated],
            now: now,
            horizonDays: 30,
            localTimeZone: shanghaiTZ
        )
        #expect(estReminders.isEmpty)
        let estPending = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [linkedPromisedEstimated],
            now: now,
            windowDays: 30,
            localTimeZone: shanghaiTZ
        )
        #expect(estPending.badgeCount == 0)
        #expect(
            ScheduledReminder(
                eventIdentity: .estimatedPayout(entitlementID: linkedPromisedEstimated.id),
                offsetLabel: "at",
                title: "T",
                body: "B",
                fireDate: now
            ) == nil
        )
    }

    // MARK: - M8② & M8③: LibraryExporter (JSON/Markdown) & OfferFieldChange History

    @Test("M8: OfferFieldChange captures dated before/after material changes on absorb and enrichment without duplicating or clobbering locks")
    func offerFieldChangeHistoryTracking() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)

        let t1 = "2026-12-01T02:00:00.000Z"
        let t2 = "2026-12-05T02:00:00.000Z"
        let t3 = "2026-12-06T02:00:00.000Z"

        let src1 = try sourceRepo.captureSource(SourceRecord(
            id: "src-amend-1",
            kind: .messages,
            streamKey: "sms:cmb",
            receivedAt: t1,
            rawText: "【招商银行】12月消费满5000返50，截止2026-12-20。"
        ), now: t1)
        let card1 = DiscoverCard(
            issuer: "招商银行",
            title: "12月消费返现",
            benefit: "满5000返50",
            category: .taskCampaign,
            audience: .all,
            cadence: "每月1次",
            deadline: "2026-12-20",
            path: nil
        )
        let (created, _) = try offerRepo.commitDiscovery(
            [.init(card: card1, target: nil, fit: nil)],
            source: src1,
            entries: [],
            attachments: [],
            now: t1
        )
        let offerID = try #require(created.first)
        var initial = try #require(try offerRepo.fetchOffer(id: offerID))
        #expect(initial.changeHistory.isEmpty)

        // Lock `cadence` so official amendment cannot overwrite it or record a change for it.
        initial = try offerRepo.updateOfferFields(
            offerId: offerID,
            patch: OfferFieldPatch(cadence: .some("用户锁定每月1次")),
            basedOn: initial,
            now: "2026-12-02T00:00:00.000Z"
        )

        // Newer official source amends `deadline`, `benefit`, `audience`, fills missing `path`, and proposes a different `cadence`.
        let src2 = try sourceRepo.captureSource(SourceRecord(
            id: "src-amend-2",
            kind: .messages,
            streamKey: "sms:cmb",
            receivedAt: t2,
            rawText: "【招商银行】12月消费返现延期至2026-12-31，加码满5000返80，受邀客户专享，路径：掌上生活App。"
        ), now: t2)
        let card2 = DiscoverCard(
            issuer: "招商银行",
            title: "12月消费返现",
            benefit: "满5000返80",
            category: .taskCampaign,
            audience: .invited,
            cadence: "每周1次",
            deadline: "2026-12-31",
            path: "掌上生活App"
        )
        _ = try offerRepo.commitDiscovery(
            [.init(card: card2, target: initial, fit: nil)],
            source: src2,
            entries: [],
            attachments: [],
            now: t2
        )

        let amended = try #require(try offerRepo.fetchOffer(id: offerID))
        #expect(amended.deadline == "2026-12-31")
        #expect(amended.benefit == "满5000返80")
        #expect(amended.audience == .invited)
        #expect(amended.path == "掌上生活App")
        #expect(amended.cadence == "用户锁定每月1次")

        // Verify dated before/after changes: deadline, benefit, audience recorded; empty->path and locked cadence NOT recorded!
        let history = amended.changeHistory
        #expect(history.count == 3)
        #expect(history.contains(OfferFieldChange(field: "deadline", previous: "2026-12-20", current: "2026-12-31", changedAt: t2, sourceId: src2.id)))
        #expect(history.contains(OfferFieldChange(field: "benefit", previous: "满5000返50", current: "满5000返80", changedAt: t2, sourceId: src2.id)))
        #expect(history.contains(OfferFieldChange(field: "audience", previous: "all", current: "invited", changedAt: t2, sourceId: src2.id)))
        #expect(!history.contains { $0.field == "path" })
        #expect(!history.contains { $0.field == "cadence" })

        // `applyAIEnrichment` records material changes and deduplicates identical (field, previous, current, sourceId).
        let enrichEvidence = OfferEvidence(
            sourceId: "src-enrich-3",
            kind: .official,
            note: "路径变更",
            observedAt: t3
        )
        let enriched = try offerRepo.applyAIEnrichment(
            offerId: offerID,
            updatedPath: "招行App-活动中心",
            newEvidence: [enrichEvidence],
            now: t3
        )
        #expect(enriched.changeHistory.count == 4)
        #expect(enriched.changeHistory.last == OfferFieldChange(
            field: "path",
            previous: "掌上生活App",
            current: "招行App-活动中心",
            changedAt: t3,
            sourceId: "src-enrich-3"
        ))

        // Re-applying same change with same sourceId does not duplicate.
        let reverted = try offerRepo.applyAIEnrichment(
            offerId: offerID,
            updatedPath: "掌上生活App",
            newEvidence: [],
            now: "2026-12-07T00:00:00.000Z"
        )
        let reapplied = try offerRepo.applyAIEnrichment(
            offerId: offerID,
            updatedPath: "招行App-活动中心",
            newEvidence: [enrichEvidence],
            now: "2026-12-08T00:00:00.000Z"
        )
        let pathMatches = reapplied.changeHistory.filter {
            $0.field == "path" && $0.previous == "掌上生活App" && $0.current == "招行App-活动中心" && $0.sourceId == "src-enrich-3"
        }
        #expect(reverted.changeHistory.count == 5)
        #expect(pathMatches.count == 1)
    }

    @Test("M8: LibraryExporter produces active-only JSON snapshot and readable Markdown")
    func libraryExporterJSONAndMarkdown() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let now = "2026-12-16T02:00:00.000Z"

        let activeHolding = try walletRepo.saveHolding(
            HoldingRecord(
                id: "h-exp-1",
                kind: .card,
                institution: "招商银行",
                name: "经典白金卡",
                network: .unionpay,
                tier: .platinum,
                cardType: .credit,
                last4: "6666"
            ),
            now: now
        )
        _ = try walletRepo.saveHolding(
            HoldingRecord(
                id: "h-exp-inactive",
                kind: .card,
                institution: "招商银行",
                name: "已停用旧卡",
                active: false
            ),
            now: now
        )

        let activeOffer = try offerRepo.insertOffer(OfferRecord(
            id: "o-exp-active",
            issuer: "招商银行",
            title: "十元风暴",
            benefit: "兑拉杆箱",
            category: .taskCampaign,
            deadline: "2026-12-31",
            userNotes: "优先凑满10000",
            isFavorite: true,
            isManual: true
        ))
        let trashedOffer = try offerRepo.insertOffer(OfferRecord(
            id: "o-exp-trashed",
            issuer: "浦发银行",
            title: "回收站里的活动",
            benefit: "不该导出",
            category: .directDiscount
        ))
        _ = try offerRepo.softDeleteOffer(offerId: trashedOffer.id, now: now)

        let activePart = try walletRepo.enableTrackingAndReminders(
            offerId: activeOffer.id,
            periodKey: "2026-12",
            subjectHoldingId: activeHolding.id,
            reminderLevel: .normal,
            now: now
        )
        _ = try walletRepo.recordManualProgress(
            ProgressSnapshot(label: "已消费", value: ScaledQuantity(decimal: 5_000, unit: .cny), cutoffDate: CivilDate(year: 2026, month: 12, day: 15), origin: .manualMac),
            basedOn: activePart,
            now: now
        )
        try container.writer.write { db in
            let trashedPart = ParticipationRecord(offerId: trashedOffer.id, periodKey: "2026-12", trackingEnabled: true)
            try trashedPart.insert(db)
        }

        let grantedExportEnts = try walletRepo.grantEntitlements([
            EntitlementRecord(
                id: "e-exp-active",
                family: .voucherInstance,
                issuer: "招商银行",
                title: "星巴克券",
                valueDisplay: "1张",
                credentialCode: "STAR-999",
                expiresAt: "2026-12-28"
            ),
            EntitlementRecord(
                id: "e-exp-trashed",
                family: .voucherInstance,
                issuer: "浦发银行",
                title: "已删除券",
                valueDisplay: "1张"
            ),
        ], now: now)
        let activeEnt = grantedExportEnts[0]
        let trashedEnt = grantedExportEnts[1]
        _ = try walletRepo.softDeleteEntitlement(id: trashedEnt.id, now: now)

        let jsonStr = try LibraryExporter.exportJSON(container: container, now: now)
        let decoded = try JSONDecoder().decode(LibraryExporter.ExportSnapshot.self, from: Data(jsonStr.utf8))
        #expect(decoded.exportedAt == now)
        #expect(decoded.offers.map(\.id) == [activeOffer.id])
        #expect(decoded.participations.map(\.id) == [activePart.id])
        #expect(decoded.entitlements.map(\.id) == [activeEnt.id])
        #expect(decoded.holdings.map(\.id) == [activeHolding.id])

        let md = try LibraryExporter.exportMarkdown(container: container, now: now)
        #expect(md.contains("## Discovery Offers (1)"))
        #expect(md.contains("十元风暴"))
        #expect(md.contains("优先凑满10000"))
        #expect(!md.contains("回收站里的活动"))
        #expect(md.contains("## Tracking Participations (1)"))
        #expect(md.contains("¥5000"))
        #expect(md.contains("## Wallet Entitlements (1)"))
        #expect(md.contains("STAR-999"))
        #expect(!md.contains("已删除券"))
        #expect(md.contains("## Holdings & Cards (1)"))
        #expect(md.contains("经典白金卡"))
        #expect(!md.contains("已停用旧卡"))
    }

    // MARK: - M9: Full 30-Day Trash Helpers

    @Test("M9: purgeOffer, batch restoreOffers/restoreEntitlements, and emptyTrash preserve active entitlements")
    func fullTrashHelpers() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let t0 = "2026-12-01T00:00:00.000Z"
        let t1 = "2026-12-10T00:00:00.000Z"

        let offerA = try offerRepo.insertOffer(OfferRecord(id: "o-m9-a", issuer: "招行", title: "活动A", benefit: "返10", category: .taskCampaign))
        let offerB = try offerRepo.insertOffer(OfferRecord(id: "o-m9-b", issuer: "工行", title: "活动B", benefit: "返20", category: .taskCampaign))
        let offerC = try offerRepo.insertOffer(OfferRecord(id: "o-m9-c", issuer: "建行", title: "活动C", benefit: "返30", category: .taskCampaign))

        _ = try walletRepo.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-12", reminderLevel: .off, now: t0)
        let linkedActiveEnt = try #require(try walletRepo.grantEntitlements([
            EntitlementRecord(
                id: "e-m9-keep",
                family: .voucherInstance,
                issuer: "招行",
                title: "已到手独立券",
                valueDisplay: "¥10",
                linkedOfferId: offerA.id
            )
        ], now: t0).first)

        // 1. Single purgeOffer cascades participation while strictly preserving independent active entitlement.
        try offerRepo.purgeOffer(offerId: offerA.id)
        #expect(try offerRepo.fetchOffer(id: offerA.id) == nil)
        #expect(try walletRepo.fetchParticipations(offerId: offerA.id).isEmpty)
        #expect(try walletRepo.fetchEntitlement(id: linkedActiveEnt.id) != nil)
        #expect(throws: OfferRepositoryError.offerNotFound("missing-offer")) {
            try offerRepo.purgeOffer(offerId: "missing-offer")
        }

        // 2. Atomic batch restoreOffers restores trashed offers and skips active/unknown IDs.
        _ = try offerRepo.softDeleteOffer(offerId: offerB.id, now: t1)
        _ = try offerRepo.softDeleteOffer(offerId: offerC.id, now: t1)
        let restoredOffers = try offerRepo.restoreOffers(offerIds: [offerB.id, "nonexistent", offerC.id, offerB.id], now: t1)
        #expect(restoredOffers.map(\.id) == [offerB.id, offerC.id])
        #expect(try offerRepo.fetchTrashOffers().isEmpty)

        // 3. Atomic batch restoreEntitlements rejoins a two-voucher group cleanly.
        let batchID = "batch-m9-vouchers"
        let group = RewardMetadata.VoucherGroup(
            revision: 1,
            members: ["v-m9-1", "v-m9-2"],
            codes: ["CODE-1", "CODE-2"],
            expiriesByCode: ["CODE-1": ["2026-12-30"], "CODE-2": ["2026-12-31"]],
            assignments: ["v-m9-1": "CODE-1", "v-m9-2": "CODE-2"]
        )
        var meta = RewardMetadata()
        meta.voucherGroup = group
        try container.writer.write { db in
            let v1 = EntitlementRecord(
                id: "v-m9-1",
                family: .voucherInstance,
                issuer: "招行",
                title: "双券#1",
                valueDisplay: "¥25",
                issuanceBatchId: batchID,
                rewardMetadata: meta
            )
            let v2 = EntitlementRecord(
                id: "v-m9-2",
                family: .voucherInstance,
                issuer: "招行",
                title: "双券#2",
                valueDisplay: "¥25",
                issuanceBatchId: batchID,
                rewardMetadata: meta
            )
            try v1.insert(db)
            try v2.insert(db)
        }
        _ = try walletRepo.softDeleteEntitlement(id: "v-m9-1", now: t1)
        _ = try walletRepo.softDeleteEntitlement(id: "v-m9-2", now: t1)
        let restoredVouchers = try walletRepo.restoreEntitlements(ids: ["v-m9-1", "v-m9-2"], now: "2026-12-11T00:00:00.000Z")
        #expect(restoredVouchers.count == 2)
        #expect(restoredVouchers[0].credentialCode == "CODE-1")
        #expect(restoredVouchers[1].credentialCode == "CODE-2")
        #expect(restoredVouchers[0].expiresAt == "2026-12-30")
        #expect(restoredVouchers[1].expiresAt == "2026-12-31")

        // 4. emptyTrash purges all trashed offers & trashed entitlements while preserving active records.
        _ = try offerRepo.softDeleteOffer(offerId: offerB.id, now: t1)
        _ = try walletRepo.softDeleteEntitlement(id: "v-m9-2", now: t1)
        let purged = try offerRepo.emptyTrash(now: "2026-12-12T00:00:00.000Z")
        #expect(purged.offersPurged == 1)
        #expect(purged.entitlementsPurged == 1)
        #expect(try offerRepo.fetchOffer(id: offerB.id) == nil)
        #expect(try offerRepo.fetchOffer(id: offerC.id) != nil)
        #expect(try walletRepo.fetchEntitlement(id: "v-m9-2") == nil)
        #expect(try walletRepo.fetchEntitlement(id: "v-m9-1") != nil)
        #expect(try walletRepo.fetchEntitlement(id: linkedActiveEnt.id) != nil)
    }

    // MARK: - Consumed Message Log (SMS vs WeChat Separated) & Error-Case Tagging / JSONL Export

    @Test("Consumed Message Log separates SMS vs WeChat, resolves linked offers/facts, tags errors, and exports JSONL")
    func consumedMessageLogAndErrorTagging() throws {
        let container = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: container)
        let offerRepo = OfferRepository(container: container)

        #expect(SourceKind.messages.consumedChannel == .sms)
        #expect(SourceKind.wxGroup.consumedChannel == .wechat)
        #expect(SourceKind.wxOfficial.consumedChannel == .wechat)
        #expect(SourceKind.manual.consumedChannel == .manualImport)
        #expect(SourceKind.poster.consumedChannel == .manualImport)

        let t1 = "2026-12-16T01:00:00.000Z"
        let t2 = "2026-12-16T02:00:00.000Z"
        let t3 = "2026-12-16T03:00:00.000Z"
        let t4 = "2026-12-16T04:00:00.000Z"
        let t5 = "2026-12-16T05:00:00.000Z"

        // 1. SMS source -> ingested via commitDiscovery (discovery_results + offers.source_ids_json)
        let smsIngested = try sourceRepo.captureSource(SourceRecord(
            id: "src-sms-ingested",
            kind: .messages,
            streamKey: "sms:95555",
            senderId: "95555",
            receivedAt: t1,
            discoverStatus: .pending,
            factStatus: .done,
            rawText: "【招商银行】12月刷卡达标送100元立减金。"
        ), now: t1)
        let (createdOffers, _) = try offerRepo.commitDiscovery(
            [.init(
                card: DiscoverCard(
                    issuer: "招商银行",
                    title: "12月达标送立减金",
                    benefit: "100元立减金",
                    category: .taskCampaign,
                    audience: .all
                ),
                target: nil,
                fit: nil
            )],
            source: smsIngested,
            entries: [],
            attachments: [],
            now: t1
        )
        let smsOfferID = try #require(createdOffers.first)

        // 2. SMS noise source -> filteredOut (both lanes done/skipped, zero linked offers/facts)
        let smsFiltered = try sourceRepo.captureSource(SourceRecord(
            id: "src-sms-filtered",
            kind: .messages,
            streamKey: "sms:95555",
            senderId: "95555",
            receivedAt: t2,
            discoverStatus: .skipped,
            factStatus: .done,
            rawText: "【招商银行】验证码123456，切勿泄露。"
        ), now: t2)

        // 3. WeChat group source -> failed lane
        let wxFailed = try sourceRepo.captureSource(SourceRecord(
            id: "src-wx-failed",
            kind: .wxGroup,
            streamKey: "wx:group-1",
            senderId: "群友甲",
            receivedAt: t3,
            discoverStatus: .failed,
            factStatus: .pending,
            failureReason: "local_model_timeout",
            rawText: "交行最红星期五名额放出来了"
        ), now: t3)

        // 4. WeChat official source -> ingested via commitDiscovery (linked offer)
        let wxOfficialIngested = try sourceRepo.captureSource(SourceRecord(
            id: "src-wx-official",
            kind: .wxOfficial,
            streamKey: "wx:official-cmb",
            senderId: "招商银行信用卡",
            receivedAt: t4,
            discoverStatus: .pending,
            factStatus: .skipped,
            rawText: "【招商银行信用卡】12月境外返现10%活动上线！"
        ), now: t4)
        let (wxOffers, _) = try offerRepo.commitDiscovery(
            [.init(
                card: DiscoverCard(
                    issuer: "招商银行",
                    title: "12月境外返现10%",
                    benefit: "境外消费返10%",
                    category: .taskCampaign,
                    audience: .all
                ),
                target: nil,
                fit: nil
            )],
            source: wxOfficialIngested,
            entries: [],
            attachments: [],
            now: t4
        )
        let wxOfferID = try #require(wxOffers.first)

        // 4B. SMS receipt source -> ingested via receipt_facts
        let smsReceipt = try sourceRepo.captureSource(SourceRecord(
            id: "src-sms-receipt",
            kind: .messages,
            streamKey: "sms:95555",
            senderId: "95555",
            receivedAt: "2026-12-16T02:30:00.000Z",
            discoverStatus: .done,
            factStatus: .pending,
            rawText: "【招商银行】您已成功报名12月达标送立减金活动，本周期2026年12月有效。"
        ), now: "2026-12-16T02:30:00.000Z")
        let factItem = FactReadItem(
            src: "B1",
            category: .enrollment,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "12月达标送立减金",
            summary: "您已成功报名12月达标送立减金活动",
            period: "2026-12"
        )
        let factCommit = try sourceRepo.commitFacts(
            [.init(fact: factItem, unresolved: [try #require(try offerRepo.fetchOffer(id: smsOfferID))])],
            source: smsReceipt,
            now: "2026-12-16T02:30:00.000Z"
        )
        #expect(factCommit.applied + factCommit.queued == 1)
        let linkedFactID = try #require(try sourceRepo.receiptFacts(for: .source(smsReceipt.id)).first?.id)

        // 5. Manual import source -> pending
        _ = try sourceRepo.captureSource(SourceRecord(
            id: "src-manual-pending",
            kind: .poster,
            streamKey: "manual:import",
            receivedAt: t5,
            discoverStatus: .pending,
            factStatus: .pending,
            rawText: "海报待解析"
        ), now: t5)

        // Strict channel separation: SMS vs WeChat vs manualImport
        let smsLog = try sourceRepo.fetchConsumedSources(channel: .sms)
        #expect(smsLog.map(\.source.id) == [smsReceipt.id, smsFiltered.id, smsIngested.id])
        #expect(smsLog.allSatisfy { $0.channel == .sms })
        #expect(smsLog[0].outcome == .ingested)
        #expect(smsLog[0].linkedReceiptFactIds == [linkedFactID])
        #expect(smsLog[1].outcome == .filteredOut)
        #expect(smsLog[2].outcome == .ingested)
        #expect(smsLog[2].linkedOfferIds == [smsOfferID])

        let wxLog = try sourceRepo.fetchConsumedSources(channel: .wechat)
        #expect(wxLog.map(\.source.id) == [wxOfficialIngested.id, wxFailed.id])
        #expect(wxLog.allSatisfy { $0.channel == .wechat })
        #expect(wxLog[0].outcome == .ingested)
        #expect(wxLog[0].linkedOfferIds == [wxOfferID])
        #expect(wxLog[1].outcome == .failed)

        let manualPending = try sourceRepo.fetchConsumedSources(channel: .manualImport, outcome: .pending)
        #expect(manualPending.map(\.source.id) == ["src-manual-pending"])

        // Error-case tagging & clearing
        #expect(try sourceRepo.exportFlaggedErrorCasesJSONL().isEmpty)
        let flaggedSms = try sourceRepo.flagSourceError(
            id: smsFiltered.id,
            category: .falseNegative,
            note: "其实包含隐藏消费券链接",
            now: "2026-12-16T06:00:00.000Z"
        )
        #expect(flaggedSms.errorFlag)
        #expect(flaggedSms.errorCategory == .falseNegative)
        #expect(flaggedSms.errorNote == "其实包含隐藏消费券链接")
        #expect(flaggedSms.flaggedAt == "2026-12-16T06:00:00.000Z")

        _ = try sourceRepo.flagSourceError(
            id: wxFailed.id,
            category: .extractionError,
            note: nil,
            now: "2026-12-16T06:01:00.000Z"
        )

        #expect(try sourceRepo.fetchConsumedSources(channel: .sms, flaggedOnly: true).map(\.source.id) == [smsFiltered.id])
        #expect(try sourceRepo.fetchConsumedSources(channel: .wechat, flaggedOnly: true).map(\.source.id) == [wxFailed.id])

        // JSONL export (all channels + per-channel)
        let allJSONL = try sourceRepo.exportFlaggedErrorCasesJSONL()
        let lines = allJSONL.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)

        let smsJSONL = try sourceRepo.exportFlaggedErrorCasesJSONL(channel: .sms)
        let smsObj = try #require(
            JSONSerialization.jsonObject(with: Data(smsJSONL.utf8)) as? [String: Any]
        )
        #expect(smsObj["source_id"] as? String == smsFiltered.id)
        #expect(smsObj["channel"] as? String == "sms")
        #expect(smsObj["kind"] as? String == "messages")
        #expect(smsObj["stream_key"] as? String == "sms:95555")
        #expect(smsObj["sender_id"] as? String == "95555")
        #expect(smsObj["received_at"] as? String == t2)
        #expect(smsObj["raw_text"] as? String == "【招商银行】验证码123456，切勿泄露。")
        #expect(smsObj["outcome"] as? String == "filtered_out")
        #expect((smsObj["linked_offer_ids"] as? [String]) == [])
        #expect((smsObj["linked_receipt_fact_ids"] as? [String]) == [])
        #expect(smsObj["error_category"] as? String == "false_negative")
        #expect(smsObj["error_note"] as? String == "其实包含隐藏消费券链接")
        #expect(smsObj["flagged_at"] as? String == "2026-12-16T06:00:00.000Z")

        let cleared = try sourceRepo.clearSourceError(id: smsFiltered.id, now: "2026-12-16T06:05:00.000Z")
        #expect(!cleared.errorFlag)
        #expect(cleared.errorCategory == nil)
        #expect(cleared.errorNote == nil)
        #expect(cleared.flaggedAt == nil)
        #expect(try sourceRepo.fetchConsumedSources(channel: .sms, flaggedOnly: true).isEmpty)

        #expect(throws: SourceRepositoryError.sourceNotFound("src-missing")) {
            try sourceRepo.flagSourceError(id: "src-missing", category: .other)
        }
        #expect(throws: SourceRepositoryError.sourceNotFound("src-missing")) {
            try sourceRepo.clearSourceError(id: "src-missing")
        }
    }
}
