import DealRadarCore
import DealRadarDomain
import Foundation
import Testing

@Suite("Event Sourcing Stage 1: Append-Only Event Log, Pure Reducer & Dual-Write Parity")
struct DealRadarEventSourcingTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-es-stage1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(
            databaseURL: dir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: dir.appendingPathComponent("Attachments", isDirectory: true)
        )
        return (repo, dir)
    }

    @Test("DealEventReducer is commutative, idempotent, preserves user overrides across AI modelEpoch replays, and matches compacted snapshots")
    func pureReducerCommutativityAuthorityLayeringAndCompaction() throws {
        let dealID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let userExpire = t0.addingTimeInterval(45 * 86_400)
        let aiV2Expire = t0.addingTimeInterval(10 * 86_400)

        let initialDeal = DealItem(
            id: dealID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "旧版描述"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行12月消费满2万返88",
            benefitSummary: "旧摘要",
            expireTime: t0.addingTimeInterval(20 * 86_400),
            discoveredAt: t0
        )

        let ev1 = try DomainEventRecord.makeDealEvent(
            dealID: dealID,
            hlc: "000001760000000000-0001-MACA",
            authority: .aiInference,
            payload: .ingested(deal: initialDeal, modelEpoch: 1),
            createdAt: t0
        )
        let ev2 = try DomainEventRecord.makeDealEvent(
            dealID: dealID,
            hlc: "000001760000010000-0001-IPHONE",
            authority: .userAuthoritative,
            payload: .fieldOverridden(patch: DealFieldPatch(
                title: "用户精修标题 · 招行2万返88",
                expireTime: userExpire
            )),
            createdAt: t0.addingTimeInterval(10)
        )

        // Newer AI model (epoch 2) re-ingests with better benefitSummary & conditions,
        // but tries to overwrite title and expireTime -> MUST NOT clobber user overrides!
        var upgradedByNewModel = initialDeal
        upgradedByNewModel.title = "模型v2重写标题"
        upgradedByNewModel.benefitSummary = "模型v2升级摘要：累计消费满2万领88元刷卡金"
        upgradedByNewModel.conditions = ["需在掌上生活提前报名"]
        upgradedByNewModel.expireTime = aiV2Expire
        let ev3 = try DomainEventRecord.makeDealEvent(
            dealID: dealID,
            hlc: "000001760000020000-0001-MACA",
            authority: .aiInference,
            payload: .ingested(deal: upgradedByNewModel, modelEpoch: 2),
            createdAt: t0.addingTimeInterval(20)
        )

        let ev4 = try DomainEventRecord.makeDealEvent(
            dealID: dealID,
            hlc: "000001760000030000-0001-IPHONE",
            authority: .userAuthoritative,
            payload: .lifecycleTransitioned(
                lifecycle: .campaign(.completed),
                explicitRestore: false,
                changedAt: t0.addingTimeInterval(30),
                clearedExpiredDate: false,
                autoCheckpointEvent: nil
            ),
            createdAt: t0.addingTimeInterval(30)
        )

        // 1. Out-of-order + duplicated input produces exact identical state as canonical order.
        let canonical = try #require(DealEventReducer.reduce([ev1, ev2, ev3, ev4]))
        let shuffledAndDuped = try #require(DealEventReducer.reduce([ev4, ev2, ev1, ev3, ev2, ev4]))
        #expect(canonical.deal.title == "用户精修标题 · 招行2万返88")
        #expect(canonical.deal.expireTime == userExpire)
        #expect(canonical.deal.benefitSummary == "模型v2升级摘要：累计消费满2万领88元刷卡金")
        #expect(canonical.deal.conditions == ["需在掌上生活提前报名"])
        #expect(canonical.deal.lifecycle == .campaign(.completed))
        #expect(canonical.lockedUserFields.contains("title"))
        #expect(canonical.lockedUserFields.contains("expireTime"))
        #expect(canonical.deal == shuffledAndDuped.deal)
        #expect(canonical.lockedUserFields == shuffledAndDuped.lockedUserFields)

        // 2. Snapshot compaction equivalence: reduce([snapshot] + tail) == reduce(fullHistory)
        let compacted = try #require(try DealEventReducer.compact(events: [ev1, ev2, ev3, ev4], retainTailCount: 1))
        #expect(compacted.retainedTail.count == 1)
        let fromCompacted = try #require(DealEventReducer.reduce([compacted.snapshot] + compacted.retainedTail))
        #expect(fromCompacted.deal == canonical.deal)
        #expect(fromCompacted.lockedUserFields == canonical.lockedUserFields)
    }

    @Test("DealRepository dual-writes domain_events atomically across full deal lifecycle and passes parity verification")
    func repositoryDualWriteParityAndSnapshotCompaction() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let initial = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 10_000,
                rewardDescription: "50元刷卡金"
            ),
            issuerName: "中国工商银行",
            domain: .bank,
            title: "工行12月满1万返50",
            benefitSummary: "满10000返50元",
            regionScope: "上海",
            sourceKind: .messages,
            sender: "95588",
            rawText: "【中国工商银行】上海地区12月满10000返50元"
        )

        // 1. Initial ingestion
        let (created, _) = try await repo.upsertLocalDeal(initial, origin: .localIngestion)
        #expect((try await repo.verifyDealEventProjection(dealID: created.id)).isExactMatch == true)

        // 2. User edits title & marks read
        var edited = created
        edited.title = "工行上海满1万返50（已报名）"
        _ = try await repo.upsertLocalDeal(edited, origin: .localUser)
        try await repo.markRead(dealID: created.id)
        #expect((try await repo.verifyDealEventProjection(dealID: created.id)).isExactMatch == true)

        // 3. Progress delta + checkpoint + soft-exclude delta
        let (_, _, deltaEvent, _) = try await repo.appendProgressDeltaReturningEvent(
            dealID: created.id,
            signedDelta: 3000,
            origin: .autoTransactionDelta,
            note: "微信消费",
            changeOrigin: .localIngestion
        )
        _ = try await repo.appendProgressCheckpoint(
            dealID: created.id,
            authoritativeValue: 6500,
            note: "工银e生活截图对账"
        )
        _ = try await repo.setProgressEventExcluded(dealID: created.id, eventID: deltaEvent.id, isExcluded: true)
        #expect((try await repo.verifyDealEventProjection(dealID: created.id)).isExactMatch == true)

        // 4. Lifecycle completion + explicit restore + soft delete
        _ = try await repo.transitionLifecycle(dealID: created.id, to: .campaign(.completed))
        _ = try await repo.transitionLifecycle(dealID: created.id, to: .campaign(.inProgress), explicitRestore: true)
        let parityBeforeDelete = try await repo.verifyDealEventProjection(dealID: created.id)
        #expect(parityBeforeDelete.isExactMatch == true)
        #expect(parityBeforeDelete.eventCount >= 8)

        // 5. Snapshot compaction checkpoint persists cleanly while keeping full event log queryable
        let snapRow = try #require(try await repo.compactDealEventSnapshot(dealID: created.id, retainTailCount: 2))
        #expect(!snapRow.snapshotHLC.isEmpty)

        // 6. Global HLC cursor feed returns all events in strict order
        let globalFeed = try await repo.loadDomainEvents(afterHLC: nil, limit: 100)
        #expect(globalFeed.count == parityBeforeDelete.eventCount)

        // 7. Soft delete keeps parity intact
        _ = try await repo.softDeleteDeals(ids: [created.id], origin: .localUser)
        let parityAfterDelete = try await repo.verifyDealEventProjection(dealID: created.id)
        #expect(parityAfterDelete.isExactMatch == true)
    }
}
