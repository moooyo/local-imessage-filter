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

    @Test("Numbered bank lounge handbook parser extracts multi-lounge sections, security areas, hours, guests & notes")
    func numberedLoungeHandbookParsing() async throws {
        let sampleHandbook = """
        温馨提示：如各地机场的贵宾室具体位置、服务时间发生变动，以机场实际情况为准。
        1.北京首都国际机场
        贵宾室位置：
        ◆T2 航站楼：安检内，5 号安检口正对面专属直梯处上三层。
        ◆T2 航站楼：安检内，12 号登机口旁 CIP 国际休息室。
        服务时间：6：30-22：30（以机场实际运营时间为准）
        使用方式：无需预约，出示机场贵宾权益券码核验。
        服务内容：会员休息室服务（免费茶点、书刊、音像），使用休息室不超过 3 小时。
        携带宾客礼遇：不可携带随行人员（可携带 2 岁以下儿童）。
        1
        2.上海浦东国际机场
        贵宾室位置：
        ◆T1 航站楼：安检前，三层出发大厅 11 号门内上海机场贵宾服务有限公司。
        ◆T2 航站楼：安检前，出发层 22 号门对面 D 岛值机柜台正后方“上海机场”。
        服务时间：6:00-23:00
        使用方式：无需预约，小程序礼券核验。
        服务内容：专用休息室、免费点心、免费饮料、协助办理换出登机牌、托运行李、引导通过安检通道。
        携带宾客礼遇：不可携带随行人员。
        3．大连周水子机场（仅限大连分行发行的绿钻卡、昀钻卡客户预约使用）
        贵宾室位置：
        ◆贵宾 B 区（出港）。
        服务时间：06:00-最晚航班。
        使用方式：提前 4 小时拨打白金贵宾客服热线 4006195599 预约。
        服务内容：茶水、点心、贵宾专用安检通道、远机位摆渡、专用停车场。
        携带宾客礼遇：仅限本人使用，全年携伴不超过 5 人次。
        备注：国际航班未开通贵宾厅服务。
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: sampleHandbook, imageData: nil),
            issuerHint: "中国农业银行"
        )

        #expect(draft.lounges.count == 5)
        let pekIntl = try #require(draft.lounges.first(where: { $0.stationCode == "PEK" && ($0.locationDetail?.contains("CIP") == true) }))
        #expect(pekIntl.terminal == "T2")
        #expect(pekIntl.securityArea == .airside)
        #expect(pekIntl.domesticOrInternational == "国际/港澳台")
        #expect(pekIntl.openHours?.hasPrefix("6:30-22:30") == true)
        #expect(pekIntl.features.contains("无需预约"))
        #expect(pekIntl.features.contains("限时 3 小时"))

        let pvgT1 = try #require(draft.lounges.first(where: { $0.stationCode == "PVG" && $0.terminal == "T1" }))
        #expect(pvgT1.securityArea == .landside)
        #expect(pvgT1.features.contains("代办值机托运"))
        #expect(pvgT1.features.contains("贵宾安检通道"))

        let dlc = try #require(draft.lounges.first(where: { $0.stationCode == "DLC" }))
        #expect(dlc.city == "大连")
        #expect(dlc.domesticOrInternational == "国内")
        #expect(dlc.notes?.contains("仅限大连分行") == true)
        #expect(dlc.features.contains("需提前 4 小时预约"))
    }

    @Test("Remote URL parser downloads CSV/HTML safely, infers bank domain, and blocks SSRF/local hosts")
    func remoteURLParsingAndSecurityGuards() async throws {
        // 1. Bank domain inference
        #expect(TravelBenefitDocumentParser.inferIssuerFromURL(URL(string: "https://www.abchina.com/cn/CreditCard/W02026.pdf")!) == "中国农业银行")
        #expect(TravelBenefitDocumentParser.inferIssuerFromURL(URL(string: "https://market.cmbchina.com/vip.xlsx")!) == "招商银行")
        #expect(TravelBenefitDocumentParser.inferIssuerFromURL(URL(string: "https://creditcard.ccb.com/transfer.csv")!) == "中国建设银行")

        // 2. Rejects local/private/file URLs (SSRF guard)
        let localReject = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .remoteURL(URL(string: "http://127.0.0.1:8080/secret.pdf")!)
        )
        #expect(localReject.lounges.isEmpty)
        #expect(localReject.warnings.first?.contains("安全限制") == true)

        let lanReject = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .remoteURL(URL(string: "http://192.168.1.10/list.pdf")!)
        )
        #expect(lanReject.warnings.first?.contains("安全限制") == true)

        let fileReject = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .remoteURL(URL(string: "file:///etc/passwd")!)
        )
        #expect(fileReject.warnings.first?.contains("http") == true)

        // 3. Remote CSV download parses cleanly via isolated temp file and preserves filename
        let csvBytes = Data("""
        城市,机场,支持区域,不含区域,公里数
        上海,上海浦东国际机场,徐汇区、静安区,崇明区,65
        """.utf8)
        let csvDraft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .remoteURL(URL(string: "https://www.abchina.com/files/transfer.csv")!),
            remoteFetcher: { _ in
                TravelRemoteDownload(data: csvBytes, mimeType: "text/csv", suggestedFilename: "农行接送机.csv")
            }
        )
        #expect(csvDraft.sourceFilename == "农行接送机.csv")
        #expect(csvDraft.transfers.count == 1)
        #expect(csvDraft.transfers.first?.stationCode == "PVG")

        // 4. Remote HTML table page strips scripts/tags and parses tabular cells
        let htmlBytes = Data("""
        <html><head><script>alert(1)</script></head><body>
        <table>
          <tr><th>城市</th><th>机场</th><th>支持区域</th></tr>
          <tr><td>广州</td><td>广州白云国际机场</td><td>天河区、越秀区、海珠区</td></tr>
        </table>
        </body></html>
        """.utf8)
        let htmlDraft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .remoteURL(URL(string: "https://www.abchina.com/cn/transfer.html")!),
            remoteFetcher: { _ in
                TravelRemoteDownload(data: htmlBytes, mimeType: "text/html", suggestedFilename: "transfer.html")
            }
        )
        #expect(htmlDraft.transfers.count == 1)
        #expect(htmlDraft.transfers.first?.city == "广州")
        #expect(htmlDraft.transfers.first?.stationCode == "CAN")
        #expect(htmlDraft.transfers.first?.supportedAreas == ["天河区", "越秀区", "海珠区"])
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
