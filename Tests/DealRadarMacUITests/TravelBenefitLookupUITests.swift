import DealRadarAI
import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class TravelBenefitLookupUITests: XCTestCase {

    func testReverseLookupByCityIATADistrictAndLiveWalletBalanceLinkage() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 20)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let card = try store.createManualHolding(
            kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "6031", region: "上海"
        )
        let pool = try store.createManualEntitlement(
            issuer: "招商银行", title: "龙腾贵宾厅点数", valueDisplay: "6 点",
            family: .allowancePool, holdingId: card.id, expiresAt: "2027-12-31",
            credentialCode: nil, initialPoints: 3.5
        )

        _ = try store.importTravelBenefit(
            kind: .transfer,
            issuer: "招商银行",
            programName: "经典白金卡 · 机场接送机",
            provider: "盛大接送",
            linkedHoldingIds: [card.id],
            linkedEntitlementIds: [pool.id],
            rules: TravelProgramRules(
                bookingLeadTime: "提前 6 小时预约",
                vehicleTypes: ["舒适型", "商务型"],
                defaultDistanceLimitKm: 65
            ),
            sourceFilename: "cmb-transfer.csv",
            lounges: [],
            transfers: [
                TravelTransferDraft(
                    city: "上海",
                    stationName: "上海浦东国际机场",
                    supportedAreas: ["徐汇区", "静安区", "浦东新区(外环内)"],
                    excludedAreas: ["崇明区", "金山区"],
                    distanceLimitKm: 65
                ),
                TravelTransferDraft(
                    city: "上海",
                    stationName: "上海虹桥站",
                    supportedAreas: ["徐汇区", "长宁区"]
                ),
            ],
            mode: .replaceProgram
        )

        // Search by IATA code "PVG" + district "徐汇" matches PVG airport entry with live balance badge
        store.travelLookupKind = .transfer
        store.travelLookupQuery = "PVG 徐汇"
        let pvgGroups = store.filteredTravelLookupGroups()
        XCTAssertEqual(pvgGroups.count, 1)
        XCTAssertEqual(pvgGroups.first?.stationCode, "PVG")
        XCTAssertEqual(pvgGroups.first?.rows.first?.balanceBadges, ["剩 3.5点"])

        // Filter by station kind `.trainStation` shows only Hongqiao Train Station
        store.travelLookupQuery = "上海"
        store.travelLookupStationKind = .trainStation
        let trainGroups = store.filteredTravelLookupGroups()
        XCTAssertEqual(trainGroups.count, 1)
        XCTAssertEqual(trainGroups.first?.stationKind, .trainStation)
        XCTAssertEqual(trainGroups.first?.stationName, "上海虹桥站")
    }
}
