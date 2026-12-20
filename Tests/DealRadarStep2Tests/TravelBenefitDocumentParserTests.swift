import Compression
import DealRadarAI
import DealRadarCore
@testable import DealRadarMacEngine
import Foundation
import Testing

@Suite("Travel Benefit Hybrid Document Parser (CSV, XLSX, Prose & Local AI)")
struct TravelBenefitDocumentParserTests {

    private final class MockTravelTransport: AIInferenceTransport, @unchecked Sendable {
        let replyJSON: String
        init(replyJSON: String) { self.replyJSON = replyJSON }
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["mock"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            AIChatResponse(content: replyJSON)
        }
    }

    @Test("Deterministic CSV parser handles multi-airport cells, inline exclusions, and general rules")
    func csvTransferTableAndRules() async throws {
        let csv = """
        城市,机场/高铁站,支持区域,不含区域,公里数,车型,备注
        上海,"上海浦东国际机场、上海虹桥国际机场","徐汇区、静安区、黄浦区、浦东新区(外环内)","崇明区、金山区",65,"舒适型、商务型","提前 6 小时预约，免费等候 60 分钟"
        北京,北京首都国际机场,"朝阳区、海淀区、东城区、西城区（不含延庆区、密云区）",,60,舒适型,超里程 ¥8/公里
        上海,上海虹桥站,上海市内环及中环内,崇明区,50,舒适型,支持高铁站接送
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: csv, imageData: nil),
            issuerHint: "招商银行"
        )

        // Shanghai splits into 2 airport entries + Beijing 1 + Shanghai Hongqiao Train Station 1 = 4
        #expect(draft.transfers.count == 4)
        let pvg = try #require(draft.transfers.first(where: { $0.stationCode == "PVG" }))
        #expect(pvg.city == "上海")
        #expect(pvg.supportedAreas.contains("徐汇区"))
        #expect(pvg.excludedAreas == ["崇明区", "金山区"])
        #expect(pvg.distanceLimitKm == 65)

        let pek = try #require(draft.transfers.first(where: { $0.stationCode == "PEK" }))
        #expect(pek.excludedAreas.contains("延庆区"))
        #expect(pek.excludedAreas.contains("密云区"))

        let train = try #require(draft.transfers.first(where: { $0.stationKind == .trainStation }))
        #expect(train.stationName == "上海虹桥站")

        #expect(draft.rules.bookingLeadTime?.contains("6") == true)
        #expect(draft.rules.freeWaitMinutes == 60)
        #expect(draft.rules.vehicleTypes.contains("舒适型"))
    }

    @Test("Deterministic TSV lounge table carries merged city cells and detects security area")
    func tsvLoungeTableMergedCells() async throws {
        let tsv = """
        城市\t机场\t航站楼\t贵宾厅名称\t位置\t营业时间\t携伴
        上海\t上海浦东国际机场\tT2\t73号登机口贵宾厅\t安检后国内出发左转50米\t06:00-22:00\t可免费带1人
        \t\tT1\tV1头等舱休息室\t安检后国际出发层\t06:30-23:00\t扣1点
        东京\t成田国际机场\tT1\tIASS Executive Lounge\t安检前4楼\t07:00-21:00\t仅限本人
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: tsv, imageData: nil),
            issuerHint: "招商银行"
        )

        #expect(draft.lounges.count == 3)
        let t1 = try #require(draft.lounges.first(where: { $0.terminal == "T1" && $0.city == "上海" }))
        #expect(t1.stationCode == "PVG")
        #expect(t1.securityArea == .airside)
        #expect(t1.domesticOrInternational == "国际/港澳台")

        let nrt = try #require(draft.lounges.first(where: { $0.city == "东京" }))
        #expect(nrt.stationCode == "NRT")
        #expect(nrt.countryRegion == "日本")
        #expect(nrt.securityArea == .landside)
    }

    @Test("Pure-Swift XLSX reader parses minimal real .xlsx ZIP archive without external dependencies")
    func minimalXLSXFileParsing() async throws {
        let sharedStringsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="6" uniqueCount="6">
          <si><t>城市</t></si>
          <si><t>机场</t></si>
          <si><t>支持区域</t></si>
          <si><t>杭州</t></si>
          <si><t>杭州萧山国际机场</t></si>
          <si><t>西湖区、滨江区、上城区</t></si>
        </sst>
        """
        let sheet1XML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>0</v></c>
              <c r="B1" t="s"><v>1</v></c>
              <c r="C1" t="s"><v>2</v></c>
            </row>
            <row r="2">
              <c r="A2" t="s"><v>3</v></c>
              <c r="B2" t="s"><v>4</v></c>
              <c r="C2" t="s"><v>5</v></c>
            </row>
          </sheetData>
        </worksheet>
        """

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-transfer-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try buildStoredZip(
            entries: [
                ("xl/sharedStrings.xml", Data(sharedStringsXML.utf8)),
                ("xl/worksheets/sheet1.xml", Data(sheet1XML.utf8)),
            ],
            to: tempURL
        )

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .fileURL(tempURL),
            issuerHint: "中国建设银行"
        )
        #expect(draft.transfers.count == 1)
        #expect(draft.transfers.first?.city == "杭州")
        #expect(draft.transfers.first?.stationCode == "HGH")
        #expect(draft.transfers.first?.supportedAreas == ["西湖区", "滨江区", "上城区"])
    }

    @Test("Local AI codec enriches unstructured prose transfer rules via AIInferenceTransport")
    func localAIProseExtraction() async {
        let mockJSON = """
        {
          "rules": {
            "bookingLeadTime": "提前 4 小时预约",
            "cancellationPolicy": "用车前 4 小时免费取消",
            "vehicleTypes": ["舒适型", "商务型"],
            "defaultDistanceLimitKm": 60,
            "freeWaitMinutes": 60,
            "overageFee": "超里程 ¥8/公里",
            "pointsCostNote": "每次扣 1 点",
            "extraNotes": ["支持同城跨区接送"]
          },
          "entries": [
            {
              "countryRegion": "中国内地",
              "city": "深圳",
              "stationName": "深圳宝安国际机场",
              "stationCode": "SZX",
              "stationKind": "airport",
              "supportedAreas": ["南山区", "福田区", "宝安区", "罗湖区"],
              "excludedAreas": ["大鹏新区"],
              "distanceLimitKm": 60
            }
          ]
        }
        """
        let transport = MockTravelTransport(replyJSON: mockJSON)
        let prose = "深圳接送机权益：宝安机场支持南山、福田、宝安、罗湖，不含大鹏新区，60公里内免费，提前4小时预约。"
        let draft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: prose, imageData: nil),
            issuerHint: "中国建设银行",
            aiTransport: transport
        )

        #expect(draft.transfers.count == 1)
        #expect(draft.transfers.first?.stationCode == "SZX")
        #expect(draft.transfers.first?.excludedAreas == ["大鹏新区"])
        #expect(draft.rules.bookingLeadTime == "提前 4 小时预约")
        #expect(draft.rules.overageFee == "超里程 ¥8/公里")
    }

    // Minimal ZIP builder (method 0 = stored) for XLSX unit testing
    private func buildStoredZip(entries: [(String, Data)], to url: URL) throws {
        var out = Data()
        var centralDir = Data()

        func appendUInt16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendUInt32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 24) & 0xFF))
        }

        for (name, body) in entries {
            let localOffset = UInt32(out.count)
            let nameData = Data(name.utf8)
            let size = UInt32(body.count)

            // Local file header
            appendUInt32(&out, 0x04034b50)
            appendUInt16(&out, 20)
            appendUInt16(&out, 0)
            appendUInt16(&out, 0) // stored
            appendUInt16(&out, 0)
            appendUInt16(&out, 0)
            appendUInt32(&out, 0) // crc ignored by reader
            appendUInt32(&out, size)
            appendUInt32(&out, size)
            appendUInt16(&out, UInt16(nameData.count))
            appendUInt16(&out, 0)
            out.append(nameData)
            out.append(body)

            // Central directory header
            appendUInt32(&centralDir, 0x02014b50)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, size)
            appendUInt32(&centralDir, size)
            appendUInt16(&centralDir, UInt16(nameData.count))
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(out.count)
        out.append(centralDir)

        // End of central directory
        appendUInt32(&out, 0x06054b50)
        appendUInt16(&out, 0)
        appendUInt16(&out, 0)
        appendUInt16(&out, UInt16(entries.count))
        appendUInt16(&out, UInt16(entries.count))
        appendUInt32(&out, UInt32(centralDir.count))
        appendUInt32(&out, cdOffset)
        appendUInt16(&out, 0)

        try out.write(to: url)
    }
}
