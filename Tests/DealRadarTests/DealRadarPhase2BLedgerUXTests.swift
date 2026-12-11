import DealRadarCore
import Foundation
import Testing

@Suite("DealRadar Phase 2B Ledger UX, Checkpoint Cutoff & Match Reconciliation Tests")
struct DealRadarPhase2BLedgerUXTests {

    private func makeTempRepository() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-phase2b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    @Test("CampaignCalendar.endOfDay computes exact Asia/Shanghai 23:59:59 for T+1 and T+2 cutoffs")
    func testEndOfDayPresets() throws {
        // 2026-06-15 14:30:00 +08:00
        let cal = CampaignCalendar.isoCalendar(timeZoneID: "Asia/Shanghai")
        let ref = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 30)))

        let t1 = CampaignCalendar.endOfDay(daysAgo: 1, from: ref, timeZoneID: "Asia/Shanghai")
        let t1Comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: t1)
        #expect(t1Comps.year == 2026)
        #expect(t1Comps.month == 6)
        #expect(t1Comps.day == 14)
        #expect(t1Comps.hour == 23)
        #expect(t1Comps.minute == 59)
        #expect(t1Comps.second == 59)

        let t2 = CampaignCalendar.endOfDay(daysAgo: 2, from: ref, timeZoneID: "Asia/Shanghai")
        let t2Comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: t2)
        #expect(t2Comps.day == 13)
        #expect(t2Comps.hour == 23)
        #expect(t2Comps.minute == 59)
        #expect(t2Comps.second == 59)
    }

    @Test("replaceCheckpointCutoff shifts T+1 bank snapshot backward, unsupersedes today's delta, and reopens post-cutoff pending matches")
    func testReplaceCheckpointCutoffReopensPostCutoffDeltasAndMatches() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cal = CampaignCalendar.isoCalendar(timeZoneID: "Asia/Shanghai")
        let yesterday1800 = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 18, minute: 0)))
        let today1000 = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 0)))
        let today1100 = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 11, minute: 0)))
        let today1400 = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 0)))
        let yesterday2359 = CampaignCalendar.endOfDay(daysAgo: 1, from: today1400)

        let campaignID = UUID()
        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000,
                rewardDescription: "50 元立减金",
                periodKey: "2026-06"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 6 月消费满 5000 返 50",
            benefitSummary: "返 50 元立减金",
            expireTime: today1400.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            discoveredAt: yesterday1800
        )
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)

        // 1. Today 10:00 SMS delta (+600) is applied.
        _ = try await repo.appendProgressDelta(
            dealID: campaignID,
            signedDelta: 600,
            effectiveAt: today1000,
            origin: .autoTransactionDelta,
            note: "微信消费",
            sourceLabel: "动账短信"
        )

        // 2. Two pending transaction matches exist: one yesterday 18:00, one today 11:00.
        let txnYesterday = TransactionEvent(
            issuerName: "招商银行",
            transactionTime: yesterday1800,
            amount: 300,
            sourceMessageID: "sms-yest-1",
            dedupHash: "hash-yest",
            sanitizedSnippet: "招行消费 300"
        )
        let txnToday = TransactionEvent(
            issuerName: "招商银行",
            transactionTime: today1100,
            amount: 450,
            sourceMessageID: "sms-today-1",
            dedupHash: "hash-today",
            sanitizedSnippet: "招行消费 450"
        )
        _ = try await repo.insertTransactionEventIfNew(txnYesterday)
        _ = try await repo.insertTransactionEventIfNew(txnToday)

        let matchYesterday = TransactionMatchRecord(
            transactionID: txnYesterday.id,
            dealID: campaignID,
            periodKey: "2026-06",
            deltaValue: 300,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: yesterday1800
        )
        let matchToday = TransactionMatchRecord(
            transactionID: txnToday.id,
            dealID: campaignID,
            periodKey: "2026-06",
            deltaValue: 450,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: today1100
        )
        try await repo.upsertTransactionMatch(matchYesterday)
        try await repo.upsertTransactionMatch(matchToday)

        // 3. Today 14:00 bank screenshot checkpoint (4000) supersedes both matches and today 10:00 delta.
        let (afterSnap, snapDerived, _) = try await repo.appendProgressCheckpoint(
            dealID: campaignID,
            authoritativeValue: 4000,
            asOf: today1400,
            origin: .screenshotCheckpoint,
            sourceLabel: "截图识别更新"
        )
        #expect(abs(snapDerived.verifiedValue - 4000) < 0.001)
        #expect(abs(snapDerived.estimatedDelta - 0) < 0.001)
        #expect(abs(snapDerived.currentValue - 4000) < 0.001)
        #expect(snapDerived.supersededDeltaIDs.count == 1)

        var pendingStream = repo.observePendingTransactionMatches().makeAsyncIterator()
        let pendingAfterSnap = try #require(try await pendingStream.next())
        #expect(pendingAfterSnap.isEmpty)

        // 4. User realizes bank screenshot is T+1 -> shifts checkpoint cutoff to yesterday 23:59:59.
        let checkpointID = try #require(snapDerived.activeCheckpointID)
        let (afterShift, shiftedDerived, _) = try await repo.replaceCheckpointCutoff(
            dealID: campaignID,
            oldEventID: checkpointID,
            newAsOf: yesterday2359
        )

        #expect(abs(shiftedDerived.verifiedValue - 4000) < 0.001)
        #expect(abs(shiftedDerived.estimatedDelta - 600) < 0.001)
        #expect(abs(shiftedDerived.currentValue - 4600) < 0.001)
        #expect(shiftedDerived.supersededDeltaIDs.isEmpty)
        #expect(shiftedDerived.activeCheckpointID != checkpointID)

        // Old checkpoint preserved as excluded (immutable CRDT event).
        let events = try #require(afterShift.campaign?.progressEvents)
        let oldEvent = try #require(events.first(where: { $0.id == checkpointID }))
        #expect(oldEvent.isExcluded == true)
        #expect(afterSnap.campaign?.progressEvents.count == 2)
        #expect(events.count == 3)

        // Today's 11:00 match reopened to pendingConfirm, while yesterday's 18:00 match stays superseded!
        let detail = try #require(try await repo.fetchDealDetail(id: campaignID))
        #expect(detail.pendingMatches.map(\.match.id) == [matchToday.id])
    }

    @Test("Excluding and restoring a checkpoint reconciles lifecycle and reopens/re-supersedes transaction matches")
    func testExcludeAndRestoreCheckpointReconcilesMatchesAndLifecycle() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: now)
        let campaignID = UUID()
        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 3000,
                rewardDescription: "30 元刷卡金",
                periodKey: periodKey
            ),
            issuerName: "交通银行",
            domain: .bank,
            title: "交行最红星期五月度消费",
            benefitSummary: "30 元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            discoveredAt: now.addingTimeInterval(-7200)
        )
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)

        let txn = TransactionEvent(
            issuerName: "交通银行",
            transactionTime: now.addingTimeInterval(-3600),
            amount: 500,
            sourceMessageID: "sms-bocom-1",
            dedupHash: "hash-bocom-1",
            sanitizedSnippet: "交行消费 500"
        )
        _ = try await repo.insertTransactionEventIfNew(txn)
        let match = TransactionMatchRecord(
            transactionID: txn.id,
            dealID: campaignID,
            periodKey: periodKey,
            deltaValue: 500,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: now.addingTimeInterval(-3600)
        )
        try await repo.upsertTransactionMatch(match)

        // Append checkpoint reaching target (3000) -> awaitingPayout, supersedes pending match.
        let (reachedDeal, reachedDerived, _) = try await repo.appendProgressCheckpoint(
            dealID: campaignID,
            authoritativeValue: 3000,
            asOf: now,
            origin: .manualCheckpoint,
            sourceLabel: "手动校准"
        )
        #expect(reachedDeal.campaignLifecycle == .awaitingPayout)
        let checkpointID = try #require(reachedDerived.activeCheckpointID)
        let detailAfterCheckpoint = try #require(try await repo.fetchDealDetail(id: campaignID))
        #expect(detailAfterCheckpoint.pendingMatches.isEmpty)

        // Exclude checkpoint -> drops back to 0 / inProgress, reopens superseded pending match!
        let (excludedDeal, excludedDerived, _) = try await repo.setProgressEventExcluded(
            dealID: campaignID,
            eventID: checkpointID,
            isExcluded: true
        )
        #expect(abs(excludedDerived.currentValue - 0) < 0.001)
        #expect(excludedDeal.campaignLifecycle == .inProgress)
        let detailAfterExclude = try #require(try await repo.fetchDealDetail(id: campaignID))
        #expect(detailAfterExclude.pendingMatches.map(\.match.id) == [match.id])

        // Restore checkpoint -> returns to 3000 / awaitingPayout, re-supersedes match!
        let (restoredDeal, restoredDerived, _) = try await repo.setProgressEventExcluded(
            dealID: campaignID,
            eventID: checkpointID,
            isExcluded: false
        )
        #expect(abs(restoredDerived.currentValue - 3000) < 0.001)
        #expect(restoredDeal.campaignLifecycle == .awaitingPayout)
        let detailAfterRestore = try #require(try await repo.fetchDealDetail(id: campaignID))
        #expect(detailAfterRestore.pendingMatches.isEmpty)
    }
}
