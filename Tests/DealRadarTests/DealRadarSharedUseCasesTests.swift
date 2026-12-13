import DealRadarAI
import DealRadarCore
import DealRadarExtensionKit
import Foundation
import Testing

@Suite("Shared Cross-Platform UseCases & ExtensionKit Tests")
struct DealRadarSharedUseCasesTests {

    private func makeTempRepository() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-usecases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    @Test("RegionFilterStore round-trips all, nationalOnly, and specific region filters cleanly")
    func regionFilterStoreRoundTrip() {
        let suiteName = "com.dealradar.test.regionfilter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefix = "test.region"
        #expect(RegionFilterStore.load(prefix: prefix, defaults: defaults) == .all)

        RegionFilterStore.save(.nationalOnly, prefix: prefix, defaults: defaults)
        #expect(RegionFilterStore.load(prefix: prefix, defaults: defaults) == .nationalOnly)

        RegionFilterStore.save(.region(name: "上海", includeNational: false), prefix: prefix, defaults: defaults)
        #expect(RegionFilterStore.load(prefix: prefix, defaults: defaults) == .region(name: "上海", includeNational: false))

        RegionFilterStore.save(.all, prefix: prefix, defaults: defaults)
        #expect(RegionFilterStore.load(prefix: prefix, defaults: defaults) == .all)
    }

    @Test("DealMutationCoordinator transitions lifecycle, records ignored/reclassified AI feedback, and mutates progress ledger")
    func dealMutationCoordinatorFeedbackAndLedger() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = DealMutationCoordinator(repository: repo)
        let deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "8月消费满5000返20",
            benefitSummary: "满5000返20",
            sender: "95555",
            rawText: "【招商银行】8月累计消费满5000元返20元刷卡金"
        )
        _ = try await repo.upsertLocalDeal(deal, origin: .localIngestion)

        let derived = await coordinator.addCampaignProgressDelta(dealID: deal.id, delta: 2500, note: "测试消费")
        #expect(derived?.currentValue == 2500)
        #expect(derived?.reachedTarget == false)

        let converted = await coordinator.convertOfferKind(dealID: deal.id, to: .reward)
        #expect(converted?.offerKind == OfferKind.reward)

        let ignored = await coordinator.transitionLifecycle(dealID: deal.id, to: .reward(.ignored))
        #expect(ignored?.lifecycle.isIgnored == true)

        let feedback = try await repo.loadAIFeedbackRecords(limit: 10)
        #expect(feedback.contains(where: { $0.correctionKind == .reclassified && $0.dealID == deal.id }))
        #expect(feedback.contains(where: { $0.correctionKind == .ignored && $0.dealID == deal.id && !$0.isDeal }))
    }

    @Test("MileageOperationsService applies all 4 ParsedMileageSnapshot branches cleanly via shared code")
    func mileageOperationsServiceFourBranches() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = MileageOperationsService(repository: repo, aiPipeline: OfferIntelligenceEngine())
        let created = try await repo.seedPresetMileageAccounts([AirlineMileageCatalog.presets[0]])
        let account = try #require(created.first)

        // Branch 1: authoritative balance checkpoint + qualifying segments
        let t1 = Date().addingTimeInterval(-60)
        let checkpointSnap = ParsedMileageSnapshot(
            tierName: "金卡",
            availableBalance: 45_000,
            qualifyingSegments: 12.5,
            summaryNote: "余额快照"
        )
        let r1 = await service.applyParsedSnapshot(checkpointSnap, to: account.id, source: .screenshot, sourceLabelPrefix: "iPhone ", asOf: t1)
        #expect(r1.updated?.currentBalance == 45_000)
        #expect(r1.updated?.qualifyingSegments == 12.5)
        #expect(r1.updated?.tierName == "金卡")

        // Branch 2: signed delta after checkpoint cutoff
        let deltaSnap = ParsedMileageSnapshot(signedDelta: 1_200, summaryNote: "乘机入账")
        let r2 = await service.applyParsedSnapshot(deltaSnap, to: account.id, source: .manual, asOf: t1.addingTimeInterval(30))
        #expect(r2.updated?.currentBalance == 46_200)

        // Branch 3: qualifying segments only
        let segSnap = ParsedMileageSnapshot(qualifyingSegments: 14.0, summaryNote: "航段更新")
        let r3 = await service.applyParsedSnapshot(segSnap, to: account.id, source: .webview)
        #expect(r3.updated?.qualifyingSegments == 14.0)

        // Branch 4: expiry batches only
        let futureDate = Date().addingTimeInterval(30 * 86400)
        let batchSnap = ParsedMileageSnapshot(
            expiringBatches: [ParsedMileageExpiryBatch(expireDate: futureDate, milesAmount: 3_500, note: "即将过期")],
            summaryNote: "到期批次"
        )
        let r4 = await service.applyParsedSnapshot(batchSnap, to: account.id, source: .screenshot)
        #expect(r4.updated?.batches.count == 1)
        #expect(r4.updated?.batches.first?.milesAmount == 3_500)
    }

    @Test("DealRadarExtensionKit SharedInboxQueue and WidgetSnapshot work with zero heavy dependencies")
    func extensionKitIndependence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-extkit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(DealRadarAppGroup.identifier == "group.com.dealradar.shared")

        let queue = try SharedInboxQueue(directoryURL: dir.appendingPathComponent("inbox"))
        let task = try queue.enqueue(intent: .importDeal, text: "【招商银行】满100减20")
        let pending = try queue.pendingTasks()
        #expect(pending.count == 1)
        #expect(pending.first?.id == task.id)
        queue.markCompleted(task)
        #expect(try queue.pendingTasks().isEmpty)

        let snapURL = dir.appendingPathComponent(WidgetSnapshot.defaultFilename)
        let snap = WidgetSnapshot(pendingRewardsCount: 4, expiringSoonCount: 1, topRewardIssuer: "招商银行")
        try WidgetSnapshotStore.write(snap, to: snapURL)
        let loaded = WidgetSnapshotStore.read(from: snapURL)
        #expect(loaded?.pendingRewardsCount == 4)
        #expect(loaded?.topRewardIssuer == "招商银行")
    }
}
