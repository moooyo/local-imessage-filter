import DealRadarCore
import Foundation
import Testing

@Suite("P0 Kernel Fixes & Public Workspace APIs")
struct WorkspacePublicAPIAndP0FixesTests {

    @Test("FitEvaluator matches active airline/loyalty memberships without falsely satisfying card-type-only clauses")
    func membershipHoldingMatchesAirlineFit() {
        let airChinaMember = HoldingRecord(
            id: "hold-ca-member",
            kind: .membership,
            institution: "国航",
            name: "凤凰知音金卡",
            active: true
        )
        let airlineOffer = OfferRecord(
            id: "offer-ca-winter",
            issuer: "中国国际航空",
            title: "冬季飞享里程加赠",
            benefit: "飞2段赠2000里程",
            category: .pointsBonus,
            fitPredicate: FitPredicate(
                clauses: [SingleCardClause(bank: "中国国际航空")]
            )
        )
        let creditCardOffer = OfferRecord(
            id: "offer-ca-credit",
            issuer: "中国国际航空",
            title: "国航联名信用卡消费礼",
            benefit: "满1000返100",
            category: .taskCampaign,
            fitPredicate: FitPredicate(
                clauses: [SingleCardClause(bank: "中国国际航空", cardType: .credit)]
            )
        )

        #expect(FitEvaluator.evaluate(offer: airlineOffer, holdings: [airChinaMember], catalogInitialized: true) == .eligible)
        #expect(FitEvaluator.evaluate(offer: creditCardOffer, holdings: [airChinaMember], catalogInitialized: true) == .pending)
    }

    @Test("AirlineValidityEvent formats qualifying segments rolloff using 航段 instead of 次")
    func airlineQualifyingSegmentUsesSegmentUnit() throws {
        let dec23 = try #require(CivilDate(isoString: "2026-12-23"))
        let account = EntitlementRecord(
            id: "ent-air-seg",
            family: .pointsMilesAccount,
            issuer: "国航",
            title: "凤凰知音",
            valueDisplay: "32,000 里程",
            buckets: [
                EntitlementBucket(
                    label: "定级航段滚动",
                    quantity: ScaledQuantity(decimal: 1.5, unit: .count),
                    expiresAt: dec23,
                    kind: .qualifyingSegmentsRolloff
                )
            ],
            state: .available
        )

        let events = CalendarPlanner.planAirlineValidityEvents(
            entitlements: [account],
            localTimeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        #expect(events.count == 1)
        #expect(events[0].detailSummary.contains("1.5航段"))
        #expect(!events[0].detailSummary.contains("1.5次"))
    }

    @Test("planCalendarEvents .trackingWorkspace projects distinct campaign deadlines and active personal reminders with issuer")
    func calendarTrackingWorkspaceIncludesDeadlinesAndPersonalReminders() throws {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let offer = OfferRecord(
            id: "offer-cal-p0",
            issuer: "招商银行",
            title: "12月消费达标",
            benefit: "满10000领星巴克",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-15"
            )
        )
        let pr = PersonalReminderTime(
            id: "pr-cal-1",
            fireAt: "2026-12-20T10:00:00+08:00",
            timeZone: "Asia/Shanghai",
            enabled: true,
            label: "核对消费进度"
        )
        let part = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            trackingSource: .explicit,
            reminderLevel: .normal,
            personalReminders: [pr]
        )
        let walletVoucher = EntitlementRecord(
            id: "ent-cal-voucher",
            family: .voucherInstance,
            issuer: "浦发银行",
            title: "瑞幸券",
            valueDisplay: "1张",
            expiresAt: "2026-12-22",
            state: .available
        )

        let trackingEvents = CalendarPlanner.planCalendarEvents(
            offers: [offer],
            participations: [part],
            entitlements: [walletVoucher],
            year: 2026,
            month: 12,
            localTimeZone: tz,
            options: .trackingWorkspace
        )
        #expect(trackingEvents.count == 3)
        #expect(trackingEvents.allSatisfy { $0.issuer == "招商银行" })
        #expect(trackingEvents.contains {
            if case .trackedOccurrence(let occ) = $0.identity { return occ.kind == .enrollmentWindow && $0.localDate.day == 15 }
            return false
        })
        #expect(trackingEvents.contains {
            if case .trackedOccurrence(let occ) = $0.identity { return occ.kind == .personalReminder && $0.localDate.day == 20 && $0.subtitle == "核对消费进度" }
            return false
        })
        #expect(trackingEvents.contains {
            if case .trackedOccurrence(let occ) = $0.identity { return occ.kind == .campaignDeadline && $0.localDate.day == 31 && $0.subtitle == "活动截止" }
            return false
        })
        #expect(!trackingEvents.contains { $0.targetRecordID == walletVoucher.id })

        // Default options preserve historical projection (occurrences + wallet + airline, no extra personal/deadline rows).
        let defaultEvents = CalendarPlanner.planCalendarEvents(
            offers: [offer],
            participations: [part],
            entitlements: [walletVoucher],
            year: 2026,
            month: 12,
            localTimeZone: tz
        )
        #expect(defaultEvents.count == 2)
        #expect(defaultEvents.contains { $0.targetRecordID == walletVoucher.id && $0.issuer == "浦发银行" })
    }

    @Test("WalletRepository manual entitlement edit, unlock, claim -> delivery lifecycle, trash listing, and workspace snapshot")
    func walletManualEntitlementAPIsAndWorkspaceSnapshot() throws {
        let db = try DatabaseContainer(inMemory: true)
        let walletRepo = WalletRepository(container: db)
        let offerRepo = OfferRepository(container: db)

        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-w-p0",
            issuer: "工商银行",
            title: "爱购咖啡",
            benefit: "30元代金券",
            category: .taskCampaign
        ))
        let granted = try walletRepo.grantEntitlements([
            EntitlementRecord(
                id: "ent-claim-p0",
                family: .recurringClaimRight,
                issuer: "工商银行",
                title: "星巴克30元待领取",
                valueDisplay: "30元",
                linkedOfferId: offer.id,
                periodKey: "2026-12",
                expiresAt: "2026-12-25",
                state: .claimable
            )
        ])
        let initial = try #require(granted.first)

        // Field edit locks modified AI-overwritable fields and enforces optimistic base check.
        let edited = try walletRepo.updateEntitlementFields(
            entitlementId: initial.id,
            patch: EntitlementFieldPatch(
                valueDisplay: "¥30 代金券",
                expiresAt: .some("2026-12-28")
            ),
            basedOn: initial
        )
        #expect(edited.valueDisplay == "¥30 代金券")
        #expect(edited.expiresAt == "2026-12-28")
        #expect(edited.isFieldLocked("value_display"))
        #expect(edited.isFieldLocked("expires_at"))
        #expect(throws: WriteConflict.stale("locked_fields_json")) {
            try walletRepo.updateEntitlementFields(
                entitlementId: initial.id,
                patch: EntitlementFieldPatch(valueDisplay: "stale"),
                basedOn: initial
            )
        }

        // Unlock releases only the requested lock.
        let unlocked = try walletRepo.unlockEntitlementField(
            entitlementId: edited.id,
            fieldKey: "expires_at",
            basedOn: edited
        )
        #expect(!unlocked.isFieldLocked("expires_at"))
        #expect(unlocked.isFieldLocked("value_display"))

        // Manual claim transitions .claimable -> .promised and locks state + payout deadline.
        let claimed = try walletRepo.recordManualClaim(
            entitlementId: unlocked.id,
            basedOn: unlocked,
            expectedPayoutDeadline: "2027-01-10"
        )
        #expect(claimed.state == .promised)
        #expect(claimed.expectedPayoutDeadline == "2027-01-10")
        #expect(claimed.isFieldLocked("state"))
        #expect(claimed.isFieldLocked("expected_payout_deadline"))

        // Manual delivery atomically fulfills source and inserts usable voucher.
        let (fulfilled, delivered) = try walletRepo.recordManualDelivery(
            entitlementId: claimed.id,
            basedOn: claimed,
            deliveredFamily: .voucherInstance,
            credentialCode: "STARBUCKS-9988",
            expiresAt: "2027-03-31",
            title: "星巴克30元券",
            now: "2026-12-17T10:00:00Z"
        )
        #expect(fulfilled.state == .fulfilled)
        #expect(fulfilled.rewardMetadata.fulfilledByIds == [delivered.id])
        #expect(delivered.state == .available)
        #expect(delivered.credentialCode == "STARBUCKS-9988")
        #expect(delivered.rewardMetadata.fulfillsIds == [fulfilled.id])

        // Soft-delete appears in fetchTrashEntitlements and is omitted from active workspace snapshot.
        _ = try walletRepo.softDeleteEntitlement(id: delivered.id, now: "2026-12-17T11:00:00Z")
        let trash = try walletRepo.fetchTrashEntitlements()
        #expect(trash.map(\.id) == [delivered.id])

        let snapshot = try walletRepo.fetchWorkspaceSnapshot()
        #expect(snapshot.offers.map(\.id) == [offer.id])
        #expect(snapshot.entitlements.map(\.id) == [fulfilled.id])
    }

    @Test("SourceRepository exposes inspection, offer-linked lookup, failed retry, reanalysis requeue, and health stats")
    func sourceRepositoryOpsQueriesAndRecovery() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: db)
        let offerRepo = OfferRepository(container: db)

        let s1 = try sourceRepo.captureSource(SourceRecord(
            id: "src-ops-1",
            kind: .messages,
            streamKey: "sms:inbox",
            upstreamId: "m1",
            receivedAt: "2026-12-10T09:00:00Z",
            discoverStatus: .done,
            factStatus: .done,
            rawText: "招行活动原文"
        ))
        let s2 = try sourceRepo.captureSource(SourceRecord(
            id: "src-ops-2",
            kind: .messages,
            streamKey: "sms:inbox",
            upstreamId: "m2",
            receivedAt: "2026-12-15T12:00:00Z",
            discoverStatus: .pending,
            factStatus: .pending,
            attachmentRetryAttempts: 1,
            rawText: "工行失败原文"
        ))
        try sourceRepo.markSourceLaneStatus(
            sourceId: s2.id,
            discoverStatus: .failed,
            failureReason: "timeout",
            now: "2026-12-15T12:01:00Z"
        )

        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-ops-1",
            issuer: "招商银行",
            title: "测试活动",
            benefit: "返现50",
            category: .taskCampaign,
            evidence: [OfferEvidence(sourceId: s1.id, kind: .official, note: "原文", observedAt: s1.receivedAt)],
            sourceIds: [s1.id]
        ))

        #expect(try sourceRepo.fetchSource(id: s1.id)?.id == s1.id)
        #expect(try sourceRepo.fetchSources(ids: [s1.id, s2.id]).map(\.id) == [s2.id, s1.id])
        #expect(try sourceRepo.fetchSources(from: "2026-12-12T00:00:00Z", to: "2026-12-16T00:00:00Z").map(\.id) == [s2.id])
        #expect(try sourceRepo.fetchSources(forOfferId: offer.id).map(\.id) == [s1.id])

        let statsBefore = try sourceRepo.fetchSourceStats()
        #expect(statsBefore.totalCount == 2)
        #expect(statsBefore.discoverDone == 1)
        #expect(statsBefore.discoverFailed == 1)
        #expect(statsBefore.factPending == 1)
        #expect(statsBefore.pendingAttachmentRetryCount == 1)
        #expect(statsBefore.latestCapturedAt == s2.receivedAt)

        #expect(try sourceRepo.fetchFailedSources().map(\.id) == [s2.id])
        let retried = try sourceRepo.retryFailedSources()
        #expect(retried == 1)
        #expect(try sourceRepo.fetchFailedSources().isEmpty)
        let s2Fetched = try sourceRepo.fetchSource(id: s2.id)
        let s2AfterRetry = try #require(s2Fetched)
        #expect(s2AfterRetry.discoverStatus == .pending)
        #expect(s2AfterRetry.failureReason == nil)

        let requeued = try sourceRepo.requeueSourcesForReanalysis(ids: [s1.id], resetDiscover: true, resetFact: false)
        #expect(requeued == 1)
        let s1Fetched = try sourceRepo.fetchSource(id: s1.id)
        let s1AfterRequeue = try #require(s1Fetched)
        #expect(s1AfterRequeue.discoverStatus == .pending)
        #expect(s1AfterRequeue.factStatus == .done)
    }
}
