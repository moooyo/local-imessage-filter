import DealRadarCore
import DealRadarMacUI
import Foundation

/// Synthetic preview alias backed directly by the production `WorkspaceStore` and shared `DealRadarMacUI` views,
/// initialized against a strictly disposable in-memory `DatabaseContainer` seeded with `SyntheticWorkspaceFixtures`.
public typealias SyntheticWorkspaceStore = WorkspaceStore

public extension WorkspaceStore {
    convenience init() {
        let seeded = Self.makeSyntheticSeededRepositories()
        self.init(
            container: seeded.0,
            runtime: nil,
            libraryRootURL: nil,
            isSyntheticPreview: true,
            fixedReferenceDate: SyntheticWorkspaceFixtures.referenceDate,
            timeZone: TimeZone(identifier: "Asia/Shanghai"),
            catalog: SyntheticWorkspaceFixtures.makeDisplayCatalog(),
            sidebarBankKeysOverride: SyntheticWorkspaceFixtures.sidebarBankKeys,
            sidebarAirlineKeysOverride: SyntheticWorkspaceFixtures.sidebarAirlineKeys,
            initialSelection: (
                offerId: SyntheticWorkspaceFixtures.OfferID.market,
                trackedOfferId: SyntheticWorkspaceFixtures.OfferID.market,
                walletRowId: "\(SyntheticWorkspaceFixtures.HoldingID.cmbClassic)::\(SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)"
            ),
            resetHandler: { Self.makeSyntheticSeededRepositories() }
        )
    }

    convenience init(container: DatabaseContainer) {
        self.init(
            container: container,
            runtime: nil,
            libraryRootURL: nil,
            isSyntheticPreview: true,
            fixedReferenceDate: SyntheticWorkspaceFixtures.referenceDate,
            timeZone: TimeZone(identifier: "Asia/Shanghai"),
            catalog: SyntheticWorkspaceFixtures.makeDisplayCatalog(),
            sidebarBankKeysOverride: SyntheticWorkspaceFixtures.sidebarBankKeys,
            sidebarAirlineKeysOverride: SyntheticWorkspaceFixtures.sidebarAirlineKeys,
            initialSelection: (
                offerId: SyntheticWorkspaceFixtures.OfferID.market,
                trackedOfferId: SyntheticWorkspaceFixtures.OfferID.market,
                walletRowId: "\(SyntheticWorkspaceFixtures.HoldingID.cmbClassic)::\(SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)"
            ),
            resetHandler: { Self.makeSyntheticSeededRepositories() }
        )
    }

    private static func makeSyntheticSeededRepositories() -> (DatabaseContainer, OfferRepository, WalletRepository, SourceRepository) {
        do {
            let container = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: container)
            let walletRepo = WalletRepository(container: container)
            let sourceRepo = SourceRepository(container: container)
            try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)
            try seedSyntheticTravelBenefits(container: container)
            return (container, offerRepo, walletRepo, sourceRepo)
        } catch {
            fatalError("Failed to initialize synthetic in-memory preview database: \(error)")
        }
    }

    private static func seedSyntheticTravelBenefits(container: DatabaseContainer) throws {
        let repo = TravelBenefitRepository(container: container)
        let now = "2026-12-18T02:00:00Z"

        // 1. CMB Transfer Program (linked to Classic Platinum & Airport Transfer entitlement)
        let cmbTransfer = TravelProgramRecord(
            id: "preview-travel-cmb-transfer",
            kind: .transfer,
            issuer: "招商银行",
            programName: "经典白金卡 · 机场接送机",
            provider: "盛大接送",
            linkedHoldingIds: [SyntheticWorkspaceFixtures.HoldingID.cmbClassic],
            linkedEntitlementIds: [SyntheticWorkspaceFixtures.EntitlementID.tripPromisedAward],
            rules: TravelProgramRules(
                bookingLeadTime: "提前 6 小时预约",
                cancellationPolicy: "用车前 4 小时免费取消",
                vehicleTypes: ["舒适型", "商务型"],
                defaultDistanceLimitKm: 65,
                freeWaitMinutes: 60,
                overageFee: "超里程 ¥8/公里",
                pointsCostNote: "每趟扣 1 次接送机资格"
            ),
            sourceFilename: "招行经典白-2026接送机覆盖表.xlsx",
            createdAt: now,
            updatedAt: now
        )
        _ = try repo.importProgram(
            program: cmbTransfer,
            transferEntries: [
                TravelTransferEntryRecord(
                    id: "preview-tr-cmb-pvg",
                    programId: cmbTransfer.id,
                    city: "上海",
                    stationName: "上海浦东国际机场",
                    stationCode: "PVG",
                    supportedAreas: ["徐汇区", "静安区", "黄浦区", "长宁区", "杨浦区", "虹口区", "普陀区", "浦东新区(外环内)"],
                    excludedAreas: ["崇明区", "金山区", "奉贤南部"],
                    distanceLimitKm: 65,
                    surchargeNote: "23:00–06:00 夜间服务加收 ¥50",
                    updatedAt: now
                ),
                TravelTransferEntryRecord(
                    id: "preview-tr-cmb-sha",
                    programId: cmbTransfer.id,
                    city: "上海",
                    stationName: "上海虹桥国际机场",
                    stationCode: "SHA",
                    supportedAreas: ["徐汇区", "静安区", "黄浦区", "长宁区", "闵行区", "浦东新区(中环内)"],
                    excludedAreas: ["崇明区", "临港新片区"],
                    distanceLimitKm: 60,
                    updatedAt: now
                ),
                TravelTransferEntryRecord(
                    id: "preview-tr-cmb-pek",
                    programId: cmbTransfer.id,
                    city: "北京",
                    stationName: "北京首都国际机场",
                    stationCode: "PEK",
                    supportedAreas: ["朝阳区", "海淀区", "东城区", "西城区", "丰台区", "顺义区"],
                    excludedAreas: ["延庆区", "密云区", "平谷区", "怀柔区"],
                    distanceLimitKm: 65,
                    updatedAt: now
                ),
            ],
            mode: .replaceProgram,
            now: now
        )

        // 2. CCB Transfer Program (Dragon Platinum · LongTeng, includes Train Station)
        let ccbTransfer = TravelProgramRecord(
            id: "preview-travel-ccb-transfer",
            kind: .transfer,
            issuer: "中国建设银行",
            programName: "龙卡白金卡 · 礼宾车接送",
            provider: "龙腾出行",
            linkedHoldingIds: [SyntheticWorkspaceFixtures.HoldingID.ccbDragon],
            rules: TravelProgramRules(
                bookingLeadTime: "提前 4 小时预约",
                cancellationPolicy: "用车前 4 小时免费取消",
                vehicleTypes: ["舒适型", "商务型", "豪华型"],
                defaultDistanceLimitKm: 60,
                freeWaitMinutes: 60,
                overageFee: "超里程 ¥8/公里",
                extraNotes: ["支持同城机场与部分高铁站接送"]
            ),
            sourceFilename: "建行大山白接送机规则.pdf",
            createdAt: now,
            updatedAt: now
        )
        _ = try repo.importProgram(
            program: ccbTransfer,
            transferEntries: [
                TravelTransferEntryRecord(
                    id: "preview-tr-ccb-pvg",
                    programId: ccbTransfer.id,
                    city: "上海",
                    stationName: "上海浦东国际机场",
                    stationCode: "PVG",
                    supportedAreas: ["上海市全境（同城 60km 内免费）"],
                    excludedAreas: ["崇明岛"],
                    distanceLimitKm: 60,
                    updatedAt: now
                ),
                TravelTransferEntryRecord(
                    id: "preview-tr-ccb-shhq",
                    programId: ccbTransfer.id,
                    city: "上海",
                    stationName: "上海虹桥站",
                    stationKind: .trainStation,
                    supportedAreas: ["徐汇区", "长宁区", "静安区", "黄浦区", "闵行区", "青浦区(东)"],
                    excludedAreas: ["崇明区", "金山区"],
                    distanceLimitKm: 50,
                    updatedAt: now
                ),
                TravelTransferEntryRecord(
                    id: "preview-tr-ccb-hgh",
                    programId: ccbTransfer.id,
                    city: "杭州",
                    stationName: "杭州萧山国际机场",
                    stationCode: "HGH",
                    supportedAreas: ["上城区", "拱墅区", "西湖区", "滨江区", "萧山区", "余杭区(主城)"],
                    excludedAreas: ["淳安县", "建德市", "桐庐县"],
                    distanceLimitKm: 60,
                    updatedAt: now
                ),
            ],
            mode: .replaceProgram,
            now: now
        )

        // 3. CMB Lounge Program (linked to Classic Platinum & Shared Lounge Pool)
        let cmbLounge = TravelProgramRecord(
            id: "preview-travel-cmb-lounge",
            kind: .lounge,
            issuer: "招商银行",
            programName: "经典白金卡 · 机场贵宾厅",
            provider: "自营",
            linkedHoldingIds: [SyntheticWorkspaceFixtures.HoldingID.cmbClassic],
            linkedEntitlementIds: [SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool],
            rules: TravelProgramRules(
                guestPolicy: "本人扣 1 点，可免费携伴 1 人（部分自营厅）",
                pointsCostNote: "每次进厅扣 1 点贵宾厅权益",
                extraNotes: ["安检前易登机通道请提前 45 分钟到场"]
            ),
            sourceFilename: "招行2026机场贵宾厅名录.xlsx",
            createdAt: now,
            updatedAt: now
        )
        _ = try repo.importProgram(
            program: cmbLounge,
            loungeEntries: [
                TravelLoungeEntryRecord(
                    id: "preview-lg-cmb-pvg-t2",
                    programId: cmbLounge.id,
                    city: "上海",
                    stationName: "上海浦东国际机场",
                    stationCode: "PVG",
                    terminal: "T2",
                    loungeName: "73 号登机口贵宾厅",
                    locationDetail: "T2 国内出发安检后左转 50 米",
                    securityArea: .airside,
                    domesticOrInternational: "国内",
                    openHours: "06:00–22:00",
                    features: ["热食", "独立安检通道", "高速 Wi-Fi"],
                    guestRule: "可免费携伴 1 人",
                    updatedAt: now
                ),
                TravelLoungeEntryRecord(
                    id: "preview-lg-cmb-pek-t3",
                    programId: cmbLounge.id,
                    city: "北京",
                    stationName: "北京首都国际机场",
                    stationCode: "PEK",
                    terminal: "T3-C",
                    loungeName: "招商银行贵宾休息室",
                    locationDetail: "T3-C 国内安检后 C08 登机口对面",
                    securityArea: .airside,
                    domesticOrInternational: "国内",
                    openHours: "06:00–22:30",
                    features: ["热食", "商务区", "淋浴"],
                    updatedAt: now
                ),
            ],
            mode: .replaceProgram,
            now: now
        )

        // 4. BOCOM Lounge Program (LongTeng, includes dining lounge & overseas Tokyo)
        let bocomLounge = TravelProgramRecord(
            id: "preview-travel-bocom-lounge",
            kind: .lounge,
            issuer: "交通银行",
            programName: "标准白金卡 · 龙腾贵宾厅",
            provider: "龙腾出行",
            linkedHoldingIds: [SyntheticWorkspaceFixtures.HoldingID.bocomPlatinum],
            rules: TravelProgramRules(
                guestPolicy: "携伴与本人同扣 1 点/人次",
                pointsCostNote: "每年 6 点龙腾（支持境内外机场及部分餐食体验厅）"
            ),
            sourceFilename: "交行白麒麟龙腾名录.csv",
            createdAt: now,
            updatedAt: now
        )
        _ = try repo.importProgram(
            program: bocomLounge,
            loungeEntries: [
                TravelLoungeEntryRecord(
                    id: "preview-lg-bocom-pvg-t2",
                    programId: bocomLounge.id,
                    city: "上海",
                    stationName: "上海浦东国际机场",
                    stationCode: "PVG",
                    terminal: "T2",
                    loungeName: "69 / 77 号 VIP 贵宾厅（含餐食厅）",
                    locationDetail: "T2 国内安检后 69 号登机口旁",
                    securityArea: .airside,
                    domesticOrInternational: "国内",
                    openHours: "06:00–22:00",
                    features: ["支持餐食体验厅", "热食", "饮品"],
                    updatedAt: now
                ),
                TravelLoungeEntryRecord(
                    id: "preview-lg-bocom-nrt",
                    programId: bocomLounge.id,
                    countryRegion: "日本",
                    city: "东京",
                    stationName: "成田国际机场",
                    stationCode: "NRT",
                    terminal: "T1",
                    loungeName: "IASS Superior Lounge 希和 -NOA-",
                    locationDetail: "T1 国际出发安检后 26 号登机口附近",
                    securityArea: .airside,
                    domesticOrInternational: "国际/港澳台",
                    openHours: "07:30–21:00",
                    features: ["境外可用", "热食", "酒水"],
                    updatedAt: now
                ),
            ],
            mode: .replaceProgram,
            now: now
        )
    }
}
