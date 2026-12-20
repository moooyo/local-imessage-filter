import Foundation
import Testing
@testable import DealRadarCore

@Suite("Travel Benefits Lookup Repository, IATA Inference & Incremental Merge")
struct TravelBenefitLookupTests {

    @Test("TravelLocationCatalog infers IATA codes, train stations, and overseas regions cleanly")
    func locationCatalogInference() {
        #expect(TravelLocationCatalog.inferStationCode(city: "上海", stationName: "上海浦东国际机场") == "PVG")
        #expect(TravelLocationCatalog.inferStationCode(city: "北京", stationName: "首都机场") == "PEK")
        #expect(TravelLocationCatalog.inferStationCode(city: "北京", stationName: "大兴国际机场") == "PKX")
        #expect(TravelLocationCatalog.inferStationCode(city: "东京", stationName: "成田国际机场") == "NRT")
        #expect(TravelLocationCatalog.inferStationKind(stationName: "上海虹桥站") == .trainStation)
        #expect(TravelLocationCatalog.inferStationKind(stationName: "杭州东站") == .trainStation)
        #expect(TravelLocationCatalog.inferStationKind(stationName: "上海虹桥国际机场") == .airport)
        #expect(TravelLocationCatalog.inferStationCode(city: "上海", stationName: "上海虹桥站") == nil)
        #expect(TravelLocationCatalog.inferCountryRegion(city: "东京", stationName: "羽田机场") == "日本")
    }

    @Test("TravelBenefitRepository supports full replacement and per-city/station incremental merge")
    func replaceAndIncrementalMerge() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = TravelBenefitRepository(container: container)

        let program = TravelProgramRecord(
            kind: .transfer,
            issuer: "招商银行",
            programName: "经典白金卡 · 机场接送机",
            provider: "盛大接送",
            linkedHoldingIds: ["card-cmb"],
            linkedEntitlementIds: ["ent-transfer"],
            rules: TravelProgramRules(
                bookingLeadTime: "提前 6 小时预约",
                vehicleTypes: ["舒适型", "商务型"],
                defaultDistanceLimitKm: 65,
                freeWaitMinutes: 60
            ),
            sourceFilename: "cmb-transfer-v1.xlsx"
        )

        let shanghai = TravelTransferEntryRecord(
            programId: program.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            supportedAreas: ["徐汇区", "静安区", "黄浦区", "浦东新区(外环内)"],
            excludedAreas: ["崇明区", "金山区"],
            distanceLimitKm: 65
        )
        let beijing = TravelTransferEntryRecord(
            programId: program.id,
            city: "北京",
            stationName: "北京首都国际机场",
            supportedAreas: ["五环内", "亦庄"],
            excludedAreas: ["延庆区", "密云区"]
        )

        let initial = try repo.importProgram(
            program: program,
            transferEntries: [shanghai, beijing],
            mode: .replaceProgram
        )
        #expect(initial.insertedCount == 2)
        #expect(initial.totalCount == 2)

        // Incremental merge: update Shanghai + add Hangzhou without losing Beijing
        let shanghaiUpdated = TravelTransferEntryRecord(
            programId: program.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            supportedAreas: ["徐汇区", "静安区", "黄浦区", "长宁区", "浦东新区"],
            excludedAreas: ["崇明区"],
            distanceLimitKm: 70
        )
        let hangzhou = TravelTransferEntryRecord(
            programId: program.id,
            city: "杭州",
            stationName: "杭州萧山国际机场",
            supportedAreas: ["上城区", "拱墅区", "西湖区", "滨江区"]
        )
        let patchProgram = TravelProgramRecord(
            kind: .transfer,
            issuer: "招商银行",
            programName: "经典白金卡 · 机场接送机",
            rules: TravelProgramRules(cancellationPolicy: "用车前 4 小时免费取消"),
            sourceFilename: "hangzhou-patch.csv"
        )

        let merged = try repo.importProgram(
            program: patchProgram,
            transferEntries: [shanghaiUpdated, hangzhou],
            mode: .mergeIncremental
        )
        #expect(merged.program.id == initial.program.id)
        #expect(merged.updatedCount == 1)
        #expect(merged.insertedCount == 1)
        #expect(merged.totalCount == 3)
        #expect(merged.program.rules.bookingLeadTime == "提前 6 小时预约")
        #expect(merged.program.rules.cancellationPolicy == "用车前 4 小时免费取消")

        let snap = try repo.fetchSnapshot()
        #expect(snap.transfers.count == 3)
        let fetchedSH = try #require(snap.transfers.first(where: { $0.city == "上海" }))
        #expect(fetchedSH.stationCode == "PVG")
        #expect(fetchedSH.distanceLimitKm == 70)
        #expect(fetchedSH.excludedAreas == ["崇明区"])

        // Full replace wipes previous cities and keeps only new batch
        let replaced = try repo.importProgram(
            program: patchProgram,
            transferEntries: [hangzhou],
            mode: .replaceProgram
        )
        #expect(replaced.totalCount == 1)
        #expect(try repo.fetchSnapshot().transfers.map(\.city) == ["杭州"])

        // Deleting program cascades to entries
        try repo.deleteProgram(id: replaced.program.id)
        let afterDelete = try repo.fetchSnapshot()
        #expect(afterDelete.programs.isEmpty)
        #expect(afterDelete.transfers.isEmpty)
    }
}
