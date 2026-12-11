import DealRadarCore
import DealRadarSync
import Foundation
import GRDB
import Testing

@Suite("DealRadar Phase 1C DealRepository Concurrency, ValueObservation & iOS Isolation Tests")
struct DealRadarPhase1CRepositoryTests {

    private func makeTempDir(prefix: String = "dealradar-p1c") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. 64-Task Concurrency, Monotonic HLC & Exact Derived Progress

    @Test("DealRepository handles 64 concurrent mixed read/write/GC tasks with zero SQLITE_BUSY, monotonic HLCs, and exact final progress")
    func repository64ConcurrentTasksStress() async throws {
        let dir = try makeTempDir(prefix: "p1c-conc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("conc.sqlite"))
        let baseDate = Date(timeIntervalSince1970: 1_786_000_000)
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: baseDate)
        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 5_000,
                periodKey: periodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "64并发压测活动",
            discoveredAt: baseDate
        )
        _ = try await repo.upsertLocalDeal(campaign)

        // 64 concurrent tasks: 32 appendProgressDelta (+100 each => +3200),
        // 16 queryDealSummaries, 8 upsertLocalDeal (on separate rewards), 8 attachment GC sweeps.
        let collectedHLCs: [HybridLogicalClock] = try await withThrowingTaskGroup(of: HybridLogicalClock?.self) { group in
            for i in 0..<64 {
                group.addTask {
                    switch i % 4 {
                    case 0, 1:
                        let (_, _, hlc) = try await repo.appendProgressDelta(
                            dealID: campaign.id,
                            signedDelta: 100,
                            effectiveAt: baseDate.addingTimeInterval(Double(i * 10)),
                            origin: .autoTransactionDelta,
                            note: "task-\(i)"
                        )
                        return hlc
                    case 2:
                        _ = try await repo.queryDealSummaries(query: DealListQuery(destination: .activeCampaigns), now: baseDate)
                        return nil
                    default:
                        if i % 8 == 3 {
                            let reward = DealItem(issuerName: "中国银行", title: "并发券_\(i)", discoveredAt: baseDate)
                            let (_, hlc) = try await repo.upsertLocalDeal(reward)
                            return hlc
                        } else {
                            _ = try await repo.attachments.runGarbageCollection()
                            return nil
                        }
                    }
                }
            }
            var hlcs: [HybridLogicalClock] = []
            for try await hlc in group {
                if let hlc { hlcs.append(hlc) }
            }
            return hlcs
        }

        // All 40 write HLCs must be strictly distinct (monotonic under serialized writer).
        #expect(Set(collectedHLCs.map(\.encodedString)).count == collectedHLCs.count)

        let finalDeal = try #require(await repo.loadDeal(id: campaign.id))
        #expect(finalDeal.campaign?.currentValue == 3_200)
        #expect(finalDeal.campaign?.progressEvents.count == 32)
    }

    // MARK: - 2. Post-Commit RepositoryChange, RemoteSync Non-Dirty & Rollback HLC Integrity

    @Test("RepositoryChange broadcasts post-commit, remoteSync does not mark dirty, and rolled-back writes leave HLC untouched")
    func postCommitChangesAndRollbackIntegrity() async throws {
        let dir = try makeTempDir(prefix: "p1c-events")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("events.sqlite"))
        let stream = repo.changes()
        var iterator = stream.makeAsyncIterator()

        let deal = DealItem(issuerName: "兴业银行", title: "立减金", lifecycle: .reward(.available))
        _ = try await repo.upsertLocalDeal(deal, origin: .localUser)

        let firstChange = await iterator.next()
        if case .dealsUpserted(let ids, let origin) = firstChange {
            #expect(ids == [deal.id])
            #expect(origin == .localUser)
        } else {
            Issue.record("Expected .dealsUpserted(.localUser)")
        }

        try await repo.markDealsSynced(ids: [deal.id])
        let hlcBeforeFailure = try await repo.currentHLC()

        // Attempt an invalid write (non-existent dealID) -> must throw, emit NO change, and leave HLC untouched.
        let missingID = UUID()
        await #expect(throws: DealRepositoryError.dealNotFound(missingID)) {
            _ = try await repo.transitionLifecycle(dealID: missingID, to: .reward(.redeemed))
        }
        #expect(try await repo.currentHLC() == hlcBeforeFailure)

        // Apply remote sync update -> emits .remoteSync and does NOT mark sync_dirty = 1.
        var remote = try #require(await repo.loadDeal(id: deal.id))
        remote.lifecycle = .reward(.redeemed)
        remote.updatedAt = Date().addingTimeInterval(60)
        remote.hlcTimestamp = HybridLogicalClock(date: Date().addingTimeInterval(60), logical: 2, nodeID: "ios").encodedString

        let (_, needsPushBack) = try await repo.applyRemoteDeal(remote)
        #expect(needsPushBack == false)
        #expect(try await repo.loadDirtyDealIDs().isEmpty)

        let secondChange = await iterator.next()
        if case .dealsUpserted(let ids, let origin) = secondChange {
            #expect(ids == [deal.id])
            #expect(origin == .remoteSync)
        } else {
            Issue.record("Expected .dealsUpserted(.remoteSync)")
        }
    }

    // MARK: - 3. Reactive GRDB ValueObservation Streams

    @Test("ValueObservation streams automatically re-emit on repository writes and progress updates")
    func valueObservationReactiveStreams() async throws {
        let dir = try makeTempDir(prefix: "p1c-obs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("obs.sqlite"))
        let now = Date()
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: now)

        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 10_000,
                periodKey: periodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷观察测试",
            discoveredAt: now
        )

        let summaryStream = repo.observeDealSummaries(
            query: DealListQuery(destination: .activeCampaigns),
            nowProvider: { now }
        )
        let bucketStream = repo.observeBucketCounts(nowProvider: { now })
        let issuerStream = repo.observeSidebarIssuerCounts(nowProvider: { now })
        let detailStream = repo.observeDealDetail(id: campaign.id)

        var summaryIt = summaryStream.makeAsyncIterator()
        var bucketIt = bucketStream.makeAsyncIterator()
        var issuerIt = issuerStream.makeAsyncIterator()
        var detailIt = detailStream.makeAsyncIterator()

        // Initial empty emissions
        #expect(try await summaryIt.next()?.isEmpty == true)
        #expect(try await bucketIt.next()?.activeCampaigns == 0)
        #expect(try await issuerIt.next()?.isEmpty == true)
        let initialDetail = try await detailIt.next()
        #expect(initialDetail != nil)
        #expect(initialDetail! == nil)

        // Insert campaign -> all 4 observations re-emit!
        _ = try await repo.upsertLocalDeal(campaign)

        let summaries1 = try #require(try await summaryIt.next())
        #expect(summaries1.count == 1)
        #expect(summaries1[0].currentValue == 0)
        #expect(try await bucketIt.next()?.activeCampaigns == 1)
        let issuers1 = try #require(try await issuerIt.next())
        #expect(issuers1.first?.issuerName == "招商银行")
        #expect(issuers1.first?.activeCount == 1)
        let detail1 = try #require(try await detailIt.next() ?? nil)
        #expect(detail1.derivedProgress?.currentValue == 0)

        // Append progress delta -> summary & detail streams update reactively!
        _ = try await repo.appendProgressDelta(
            dealID: campaign.id,
            signedDelta: 2_500,
            effectiveAt: now,
            origin: .autoTransactionDelta,
            note: "星巴克"
        )

        let summaries2 = try #require(try await summaryIt.next())
        #expect(summaries2.first?.currentValue == 2_500)
        let detail2 = try #require(try await detailIt.next() ?? nil)
        #expect(detail2.derivedProgress?.currentValue == 2_500)
        #expect(detail2.progressEvents.count == 1)
    }

    // MARK: - 4. Derived Expiration SQL == Swift 1:1 Parity (Zero Writes Past Midnight)

    @Test("SQL derived expiration matches Swift isEffectivelyExpired identically across all 5 cases with zero midnight DB writes")
    func derivedExpirationSQLMatchesSwiftParity() async throws {
        let dir = try makeTempDir(prefix: "p1c-expiry")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("expiry.sqlite"))
        let base = Date(timeIntervalSince1970: 1_786_000_000)

        let datedExpired = DealItem(issuerName: "招商银行", title: "1_datedExpired", expireTime: base.addingTimeInterval(-60), discoveredAt: base.addingTimeInterval(-86_400))
        let datedFuture = DealItem(issuerName: "招商银行", title: "2_datedFuture", expireTime: base.addingTimeInterval(3600), discoveredAt: base.addingTimeInterval(-86_400))
        let undatedRewardOld = DealItem(issuerName: "招商银行", title: "3_undatedRewardOld", discoveredAt: base.addingTimeInterval(-31 * 86_400))
        let undatedRewardFresh = DealItem(issuerName: "招商银行", title: "4_undatedRewardFresh", discoveredAt: base.addingTimeInterval(-10 * 86_400))
        let undatedRecurringOld = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 5_000),
            issuerName: "招商银行",
            title: "5_undatedRecurringOld",
            discoveredAt: base.addingTimeInterval(-46 * 86_400)
        )
        let undatedRecurringMid = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 5_000),
            issuerName: "招商银行",
            title: "6_undatedRecurringMid",
            discoveredAt: base.addingTimeInterval(-35 * 86_400)
        )
        let userEditedOld = DealItem(
            issuerName: "招商银行",
            title: "7_userEditedOld",
            discoveredAt: base.addingTimeInterval(-60 * 86_400),
            userEdited: true
        )

        let all = [datedExpired, datedFuture, undatedRewardOld, undatedRewardFresh, undatedRecurringOld, undatedRecurringMid, userEditedOld]
        _ = try await repo.upsertLocalDealsBatch(all)
        let hlcBeforeClockAdvance = try await repo.currentHLC()

        // Verify SQL expired bucket == Swift isEffectivelyExpired(now: base) 1:1.
        let sqlExpired = try await repo.queryDealSummaries(query: DealListQuery(destination: .expired), now: base)
        let swiftExpiredIDs = Set(all.filter { $0.isEffectivelyExpired(now: base) }.map(\.id))
        #expect(Set(sqlExpired.map(\.id)) == swiftExpiredIDs)
        #expect(swiftExpiredIDs == Set([datedExpired.id, undatedRewardOld.id, undatedRecurringOld.id]))

        // Advancing clock by 2 hours causes `datedFuture` to expire in SQL & Swift with ZERO DB writes!
        let later = base.addingTimeInterval(7200)
        let sqlExpiredLater = try await repo.queryDealSummaries(query: DealListQuery(destination: .expired), now: later)
        let swiftExpiredLaterIDs = Set(all.filter { $0.isEffectivelyExpired(now: later) }.map(\.id))
        #expect(Set(sqlExpiredLater.map(\.id)) == swiftExpiredLaterIDs)
        #expect(swiftExpiredLaterIDs.contains(datedFuture.id))
        #expect(try await repo.currentHLC() == hlcBeforeClockAdvance)
    }

    // MARK: - 5. iOS Storage Isolation (0xdead10cc), WidgetSnapshotSubscriber & AI Feedback

    @Test("DatabaseContainer resolves private Application Support path (never App Group), WidgetSnapshotSubscriber writes atomic JSON, and AI feedback retrieves matches")
    func storageIsolationWidgetSubscriberAndAIFeedback() async throws {
        let defaultURL = try DatabaseContainer.defaultDatabaseURL()
        #expect(defaultURL.path.contains("Application Support/DealRadar/dealradar.sqlite"))
        #expect(!defaultURL.path.contains("group.com.dealradar.shared"))

        let dir = try makeTempDir(prefix: "p1c-iso")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("iso.sqlite"))
        let snapshotURL = dir.appendingPathComponent("widget-snapshot.json")

        let widgetTask = DealRepositorySubscribers.startWidgetSnapshotSubscriber(
            repository: repo,
            snapshotURL: snapshotURL,
            debounceNanoseconds: 20_000_000
        )
        defer { widgetTask.cancel() }

        let reward = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "周三5折美食券",
            expireTime: Date().addingTimeInterval(10 * 3600)
        )
        _ = try await repo.upsertLocalDeal(reward)

        // Wait briefly for the debounced subscriber to atomically write widget-snapshot.json.
        var loadedSnapshot: WidgetSnapshot?
        for _ in 0..<30 {
            if let snap = WidgetSnapshotStore.read(from: snapshotURL) {
                loadedSnapshot = snap
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let snap = try #require(loadedSnapshot)
        #expect(snap.pendingRewardsCount == 1)
        #expect(snap.topRewardTitle == "周三5折美食券")

        // Verify normalized ai_feedback_records storage & bigram retrieval.
        try await repo.recordAIFeedback(AIFeedbackRecord(
            dealID: reward.id,
            snippet: "【中国农业银行】消费进阶享多倍福气值，累计消费满2万元达标",
            isDeal: true,
            issuerName: "中国农业银行",
            domain: .bank,
            offerKind: .campaign,
            correctionKind: .editedMetadata
        ))
        let examples = try await repo.retrieveFeedbackExamples(for: "中国农业银行消费进阶享多倍福气值满3万元", limit: 2)
        #expect(examples.count == 1)
        #expect(examples[0].issuerName == "中国农业银行")
        #expect(examples[0].offerKind == .campaign)
    }
}
