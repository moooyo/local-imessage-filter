@testable import DealRadarAI
@testable import DealRadarCore
@testable import DealRadarMacEngine
import Foundation
import Testing

@Suite("Travel Benefit Automation Blind Spot Regressions")
struct TravelBenefitBlindSpotTests {

    private actor SequencedMockTransport: AIInferenceTransport {
        private let responses: [Result<AIChatResponse, any Error>]
        private var index = 0
        private(set) var receivedRequests: [AIChatRequest] = []

        init(responses: [Result<AIChatResponse, any Error>]) {
            self.responses = responses
        }

        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["mock"]) }

        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            receivedRequests.append(request)
            let current = index
            index += 1
            let item = responses[min(current, responses.count - 1)]
            return try item.get()
        }
    }

    // MARK: - 1. Prose vs CSV Classification

    @Test("Comma-bearing prose is not misclassified as CSV and falls through to prose/AI parsing")
    func proseWithCommasNotMisclassifiedAsCSV() async throws {
        let prose = """
        招商银行经典白金卡接送机规则
        上海：浦东机场、虹桥机场（支持徐汇、静安，不含崇明，限65公里）
        预约须知: 提前6小时, 免费取消, 舒适型
        """

        // Offline parse: must NOT turn "预约须知: 提前6小时" into a city/station CSV row.
        let offlineDraft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: prose, imageData: nil),
            issuerHint: "招商银行"
        )
        #expect(offlineDraft.transfers.count == 2)
        #expect(offlineDraft.transfers.allSatisfy { $0.city == "上海" })
        #expect(Set(offlineDraft.transfers.compactMap(\.stationCode)) == ["PVG", "SHA"])
        #expect(!offlineDraft.transfers.contains(where: { $0.city.contains("预约须知") }))

        // Multi-line prose with commas and rule keywords must also NOT trigger tabular detection.
        let multiLineRuleProse = """
        提前6小时预约, 免费65公里, 舒适型车型
        请提前6小时预约, 免费取消, 支持舒适型
        免费等候60分钟, 超里程每公里8元, 节假日通用
        """
        #expect(TravelBenefitDocumentParser.detectGenuineTable(in: multiLineRuleProse, kind: .transfer) == nil)

        // When AI transport is available, comma-bearing prose must reach local AI rather than short-circuiting as CSV.
        let mockJSON = """
        {
          "rules": {
            "bookingLeadTime": "提前 6 小时预约",
            "cancellationPolicy": "免费取消",
            "vehicleTypes": ["舒适型"]
          },
          "entries": [
            { "city": "上海", "stationName": "上海浦东国际机场", "stationCode": "PVG", "supportedAreas": ["徐汇", "静安"], "excludedAreas": ["崇明"], "distanceLimitKm": 65 },
            { "city": "上海", "stationName": "上海虹桥国际机场", "stationCode": "SHA", "supportedAreas": ["徐汇", "静安"], "excludedAreas": ["崇明"], "distanceLimitKm": 65 }
          ]
        }
        """
        let transport = SequencedMockTransport(responses: [.success(AIChatResponse(content: mockJSON))])
        let aiDraft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: prose, imageData: nil),
            issuerHint: "招商银行",
            aiTransport: transport
        )
        #expect(await transport.receivedRequests.count == 1)
        #expect(aiDraft.transfers.count == 2)
        #expect(aiDraft.rules.cancellationPolicy == "免费取消")
    }

    @Test("Genuine headerless CSV and pipe tables with travel location signals still parse as tables")
    func genuineHeaderlessTableStillDetected() async {
        let headerlessCSV = """
        上海,上海浦东国际机场,徐汇区、静安区,崇明区,65
        北京,北京首都国际机场,朝阳区、海淀区,延庆区,60
        """
        let draft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: headerlessCSV, imageData: nil)
        )
        #expect(draft.transfers.count == 2)
        #expect(Set(draft.transfers.compactMap(\.stationCode)) == ["PVG", "PEK"])
    }

    // MARK: - 2. Excel Column Header Alignment

    @Test("City header variants (服务城市, 城市名称, 覆盖城市) and 贵宾厅位置 align between scoring and column mapping")
    func excelCityHeaderVariantsAlign() async throws {
        for cityHeader in ["服务城市", "城市名称", "覆盖城市"] {
            let csv = """
            \(cityHeader),服务机场,覆盖区域,不含区域,里程上限
            杭州,杭州萧山国际机场,西湖区、滨江区,富阳区,60
            成都,成都天府国际机场,锦江区、高新区,简阳市,70
            """
            let draft = await TravelBenefitDocumentParser.parse(
                kind: .transfer,
                source: .pasted(text: csv, imageData: nil)
            )
            #expect(draft.transfers.count == 2, "Expected 2 rows for header \(cityHeader)")
            #expect(Set(draft.transfers.map(\.city)) == ["杭州", "成都"])
            #expect(Set(draft.transfers.compactMap(\.stationCode)) == ["HGH", "TFU"])
        }

        let loungeCSV = """
        服务城市,机场,航站楼,贵宾厅位置,贵宾厅名称,营业时间
        上海,上海浦东国际机场,T2,安检后左转50米,73号登机口贵宾厅,06:00-22:00
        """
        let loungeDraft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: loungeCSV, imageData: nil)
        )
        #expect(loungeDraft.lounges.count == 1)
        let lounge = try #require(loungeDraft.lounges.first)
        #expect(lounge.city == "上海")
        #expect(lounge.loungeName == "73号登机口贵宾厅")
        #expect(lounge.locationDetail == "安检后左转50米")
    }

    // MARK: - 3. Merged-Cell lastStation Carry-Forward Leak

    @Test("Changing rawCity with empty rawStation resets lastStation instead of leaking previous city's airport")
    func mergedCellLastStationResetOnCityChange() async throws {
        let tsv = """
        城市\t机场\t航站楼\t贵宾厅名称\t位置
        上海\t上海浦东国际机场\tT2\t73号登机口贵宾厅\t安检后国内出发
        \t\tT1\tV1头等舱休息室\t安检后国际出发
        杭州\t\tT3\t杭州贵宾厅A\t安检后近B10登机口
        \t\tT4\t杭州贵宾厅B\t安检后近C05登机口
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: tsv, imageData: nil)
        )
        #expect(draft.lounges.count == 4)

        let shT1 = try #require(draft.lounges.first(where: { $0.loungeName == "V1头等舱休息室" }))
        #expect(shT1.city == "上海")
        #expect(shT1.stationName == "上海浦东国际机场")
        #expect(shT1.stationCode == "PVG")

        let hzA = try #require(draft.lounges.first(where: { $0.loungeName == "杭州贵宾厅A" }))
        #expect(hzA.city == "杭州")
        #expect(hzA.stationName == "杭州机场")
        #expect(hzA.stationCode == "HGH")

        let hzB = try #require(draft.lounges.first(where: { $0.loungeName == "杭州贵宾厅B" }))
        #expect(hzB.city == "杭州")
        #expect(hzB.stationName == "杭州机场")
        #expect(hzB.stationCode == "HGH")
    }

    // MARK: - 4. Multi-Sheet XLSX & OOXML Phonetic Ruby (<rPh>) Stripping

    @Test("Multi-sheet XLSX parses each worksheet independently, skips cover sheets, and strips <rPh> ruby text")
    func multiSheetXLSXAndRubyTextStripping() async throws {
        let sharedStringsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="18" uniqueCount="18">
          <si><t>2026年白金卡贵宾厅使用说明</t></si>
          <si><t>提前 4 小时预约，可免费携伴 1 人</t></si>
          <si><t>城市名称</t></si>
          <si><t>机场</t></si>
          <si><t>航站楼</t></si>
          <si><t>贵宾厅名称</t></si>
          <si><t>营业时间</t></si>
          <si><t>上海</t><rPh sb="0" eb="2"><t>シャンハイ</t></rPh><phoneticPr fontId="1" type="noConversion"/></si>
          <si><t>上海浦东国际机场</t><rPh sb="0" eb="2"><t>shang hai</t></rPh></si>
          <si><t>T2</t></si>
          <si><t>73号登机口贵宾厅</t></si>
          <si><t>06:00-22:00</t></si>
          <si><t>国家/地区</t></si>
          <si><t>服务城市</t></si>
          <si><t>位置</t></si>
          <si><t>日本</t><rPh sb="0" eb="2"><t>ニホン</t></rPh></si>
          <si><t>东京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></si>
          <si><t>成田国际机场</t><rPh sb="0" eb="2"><t>ナリタ</t></rPh></si>
        </sst>
        """
        // Sheet 1: Cover / rules sheet with no table header
        let coverSheetXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1" t="s"><v>0</v></c></row>
            <row r="2"><c r="A2" t="s"><v>1</v></c></row>
          </sheetData>
        </worksheet>
        """
        // Sheet 2: Domestic lounges with column order [城市名称, 机场, 航站楼, 贵宾厅名称, 营业时间]
        let domesticSheetXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>2</v></c>
              <c r="B1" t="s"><v>3</v></c>
              <c r="C1" t="s"><v>4</v></c>
              <c r="D1" t="s"><v>5</v></c>
              <c r="E1" t="s"><v>6</v></c>
            </row>
            <row r="2">
              <c r="A2" t="s"><v>7</v></c>
              <c r="B2" t="s"><v>8</v></c>
              <c r="C2" t="s"><v>9</v></c>
              <c r="D2" t="s"><v>10</v></c>
              <c r="E2" t="s"><v>11</v></c>
            </row>
            <row r="3">
              <c r="A3" t="inlineStr"><is><t>北京</t><rPh sb="0" eb="2"><t>ペキン</t></rPh></is></c>
              <c r="B3" t="inlineStr"><is><t>北京首都国际机场</t></is></c>
              <c r="C3" t="inlineStr"><is><t>T3</t></is></c>
              <c r="D3" t="inlineStr"><is><t>国航头等舱休息室</t></is></c>
              <c r="E3" t="inlineStr"><is><t>05:30-23:00</t></is></c>
            </row>
          </sheetData>
        </worksheet>
        """
        // Sheet 3: Overseas lounges with DIFFERENT column order [国家/地区, 服务城市, 贵宾厅名称, 机场, 位置]
        let overseasSheetXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>12</v></c>
              <c r="B1" t="s"><v>13</v></c>
              <c r="C1" t="s"><v>5</v></c>
              <c r="D1" t="s"><v>3</v></c>
              <c r="E1" t="s"><v>14</v></c>
            </row>
            <row r="2">
              <c r="A2" t="s"><v>15</v></c>
              <c r="B2" t="s"><v>16</v></c>
              <c r="C2" t="inlineStr"><is><t>IASS Executive Lounge</t></is></c>
              <c r="D2" t="s"><v>17</v></c>
              <c r="E2" t="inlineStr"><is><t>安检前4楼</t></is></c>
            </row>
          </sheetData>
        </worksheet>
        """

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-multisheet-ruby-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try buildStoredZip(
            entries: [
                ("xl/sharedStrings.xml", Data(sharedStringsXML.utf8)),
                ("xl/worksheets/sheet1.xml", Data(coverSheetXML.utf8)),
                ("xl/worksheets/sheet2.xml", Data(domesticSheetXML.utf8)),
                ("xl/worksheets/sheet3.xml", Data(overseasSheetXML.utf8)),
            ],
            to: tempURL
        )

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .fileURL(tempURL)
        )

        #expect(draft.lounges.count == 3)
        #expect(draft.warnings.isEmpty)
        #expect(draft.rules.bookingLeadTime?.contains("4") == true)
        #expect(draft.rules.guestPolicy?.contains("免费携伴") == true)

        let sh = try #require(draft.lounges.first(where: { $0.stationCode == "PVG" }))
        #expect(sh.city == "上海")
        #expect(sh.stationName == "上海浦东国际机场")
        #expect(!sh.city.contains("シャンハイ"))
        #expect(!sh.stationName.contains("shang hai"))

        let bj = try #require(draft.lounges.first(where: { $0.stationCode == "PEK" }))
        #expect(bj.city == "北京")
        #expect(!bj.city.contains("ペキン"))

        let tokyo = try #require(draft.lounges.first(where: { $0.stationCode == "NRT" }))
        #expect(tokyo.countryRegion == "日本")
        #expect(tokyo.city == "东京")
        #expect(tokyo.loungeName == "IASS Executive Lounge")
        #expect(tokyo.securityArea == .landside)
    }

    // MARK: - 5. Multi-Part Numbered Handbooks, Unmatched Paren & Wrapped Hours

    @Test("Multi-part numbered handbook restarts at 1, recovers from unmatched '（', and captures wrapped hours cleanly")
    func multiPartHandbookUnmatchedParenAndWrappedHours() async throws {
        let handbook = """
        1.北京首都国际机场
        贵宾室位置：
        ◆T2 航站楼：安检内，5号安检口旁。
        服务时间：06:00-22:00
        （节假日及夜间延误航班顺延至末班）
        使用方式：无需预约。
        2.大连周水子机场（仅限大连分行白金卡客户
        贵宾室位置：
        ◆贵宾B区（出港）。
        服务时间：06:30-21:30
        3.深圳宝安国际机场
        贵宾室位置：
        ◆安检后贵宾厅：
        1.深圳机场T3航站楼国内出发安检后V1休息室
        2.深圳机场T3航站楼国内出发安检后V2休息室
        服务时间：
        06:00-22:30
        （以实际航班为准）
        二、境外机场贵宾厅
        1.香港国际机场
        贵宾室位置：
        ◆T1 航站楼：安检后，近1号登机口环亚贵宾室。
        服务时间：06:00-23:30
        2.东京成田国际机场
        贵宾室位置：
        ◆T1 航站楼：安检前4楼 IASS 贵宾厅。
        服务时间：07:00-21:00
        1.上海虹桥高铁站
        贵宾室位置：
        ◆出发层2F悦途高铁贵宾厅。
        服务时间：07:00-21:00
        2.南京南站（江苏）
        贵宾室位置：
        ◆候车室B12检票口旁悦途贵宾厅。
        服务时间：07:00-21:00
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: handbook, imageData: nil)
        )

        // 1 (PEK) + 1 (DLC) + 2 (SZX sub-items) + 1 (HKG) + 1 (NRT) + 1 (Hongqiao HSR) + 1 (Nanjing South) = 8 lounges
        #expect(draft.lounges.count == 8)

        // Wrapped hours populate openHours and do NOT leak into locationDetail
        let pek = try #require(draft.lounges.first(where: { $0.stationCode == "PEK" }))
        #expect(pek.openHours == "06:00-22:00（节假日及夜间延误航班顺延至末班）")
        #expect(pek.locationDetail?.contains("节假日") == false)

        // Unmatched '（' does not swallow body or section 3
        let dlc = try #require(draft.lounges.first(where: { $0.stationCode == "DLC" }))
        #expect(dlc.stationName == "大连周水子机场")
        #expect(dlc.notes?.contains("仅限大连分行白金卡客户") == true)
        #expect(dlc.openHours == "06:30-21:30")

        // Sub-numbered items inside SZX stayed under SZX and captured multi-line hours after bare "服务时间："
        let szxLounges = draft.lounges.filter { $0.stationCode == "SZX" }
        #expect(szxLounges.count == 2)
        #expect(szxLounges.allSatisfy { $0.openHours == "06:00-22:30（以实际航班为准）" })
        #expect(szxLounges.allSatisfy { !($0.locationDetail?.contains("以实际航班为准") ?? false) })

        // Part 2 restarted after divider
        let hkg = try #require(draft.lounges.first(where: { $0.stationCode == "HKG" }))
        #expect(hkg.countryRegion == "中国香港")
        let nrt = try #require(draft.lounges.first(where: { $0.stationCode == "NRT" }))
        #expect(nrt.countryRegion == "日本")

        // Part 3 restarted directly without divider, including "南京南站（江苏）"
        let hongqiao = try #require(draft.lounges.first(where: { $0.stationName == "上海虹桥高铁站" }))
        #expect(hongqiao.stationKind == .trainStation)
        let nanjing = try #require(draft.lounges.first(where: { $0.stationName == "南京南站" }))
        #expect(nanjing.stationKind == .trainStation)
        #expect(nanjing.city == "南京")
    }

    // MARK: - 6. Colliding 28-Char locationDetail Prefix Disambiguation

    @Test("Distinct lounges sharing first 28 chars of locationDetail get unique names/dedupKeys and are all persisted")
    func collidingLocationPrefixDisambiguatedAndPersisted() async throws {
        let handbook = """
        1.北京首都国际机场
        贵宾室位置：
        ◆T3 航站楼：安检后国内出发大厅四层中央东侧走廊尽头直行左转100米处东区头等舱贵宾厅。
        ◆T3 航站楼：安检后国内出发大厅四层中央东侧走廊尽头直行左转100米处西区商务舱贵宾厅。
        ◆T3 航站楼：安检后国内出发大厅四层中央东侧走廊尽头直行左转100米处12号登机口旁休息室。
        ◆T3 航站楼：安检后国内出发大厅四层中央东侧走廊尽头直行左转100米处15号登机口旁休息室。
        服务时间：06:00-22:00
        2.上海浦东国际机场
        贵宾室位置：
        ◆T2 航站楼：安检内，73号登机口旁。
        服务时间：06:00-22:00
        """

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .lounge,
            source: .pasted(text: handbook, imageData: nil)
        )

        let pekLounges = draft.lounges.filter { $0.stationCode == "PEK" }
        #expect(pekLounges.count == 4)
        let uniqueNames = Set(pekLounges.map(\.loungeName))
        #expect(uniqueNames.count == 4)
        #expect(pekLounges.contains(where: { $0.loungeName.contains("12号登机口") }))
        #expect(pekLounges.contains(where: { $0.loungeName.contains("15号登机口") }))

        // Importing into repository must keep all 4 distinct PEK lounges + 1 PVG lounge = 5 total.
        let container = try DatabaseContainer(inMemory: true)
        let repo = TravelBenefitRepository(container: container)
        let program = TravelProgramRecord(kind: .lounge, issuer: "中国农业银行", programName: "精粹白 · 贵宾厅")
        let records = draft.lounges.map { $0.toRecord(programId: program.id) }
        let outcome = try repo.importProgram(program: program, loungeEntries: records, mode: .replaceProgram)
        #expect(outcome.insertedCount == 5)
        #expect(outcome.totalCount == 5)

        // Repository safety net: even direct records with identical loungeName but distinct locationDetail are preserved,
        // while an identical duplicate row is still deduplicated.
        let directA = TravelLoungeEntryRecord(
            programId: program.id, city: "广州", stationName: "广州白云国际机场", terminal: "T2",
            loungeName: "头等舱休息室", locationDetail: "安检后近B50登机口"
        )
        let directB = TravelLoungeEntryRecord(
            programId: program.id, city: "广州", stationName: "广州白云国际机场", terminal: "T2",
            loungeName: "头等舱休息室", locationDetail: "安检后近B78登机口"
        )
        let directADup = TravelLoungeEntryRecord(
            programId: program.id, city: "广州", stationName: "广州白云国际机场", terminal: "T2",
            loungeName: "头等舱休息室", locationDetail: "安检后近B50登机口"
        )
        let directOutcome = try repo.importProgram(
            program: program,
            loungeEntries: [directA, directB, directADup],
            mode: .replaceProgram
        )
        #expect(directOutcome.insertedCount == 2)
        #expect(directOutcome.totalCount == 2)
    }

    // MARK: - 7. Overlong Newline-Free Line Chunking

    @Test("splitIntoChunks splits dense newline-free text cleanly within chunk limits")
    func splitOverlongNewlineFreeLines() {
        let sentence = "上海浦东国际机场支持徐汇区、静安区、黄浦区、浦东新区外环内接送服务，不含崇明区与金山区，免费里程65公里。"
        let denseParagraph = Array(repeating: sentence, count: 60).joined() // ~3,180 chars, zero newlines
        let chunks = TravelBenefitRuleCodec.splitIntoChunks(denseParagraph, limit: 600)

        #expect(chunks.count >= 6)
        #expect(chunks.allSatisfy { $0.count <= 600 && !$0.isEmpty })
        #expect(chunks.dropLast().allSatisfy { $0.hasSuffix("。") })
        #expect(chunks.joined() == denseParagraph)

        // Unbroken wall of characters with no punctuation still obeys hard limit without data loss.
        let unbroken = String(repeating: "A", count: 1_250)
        let hardChunks = TravelBenefitRuleCodec.splitIntoChunks(unbroken, limit: 400)
        #expect(hardChunks.count == 4)
        #expect(hardChunks.allSatisfy { $0.count <= 400 })
        #expect(hardChunks.joined() == unbroken)
    }

    // MARK: - 8. Tolerant LLM JSON Decoding & Chunk Failure/Truncation Warnings

    @Test("TravelBenefitRuleCodec tolerates minor JSON type drift and surfaces chunk decode/truncation warnings")
    func tolerantDecodingAndChunkWarnings() async throws {
        let driftedJSON = """
        {
          "rules": {
            "bookingLeadTime": "提前 6 小时预约",
            "vehicleTypes": "舒适型、商务型",
            "defaultDistanceLimitKm": "65公里",
            "freeWaitMinutes": "60分钟",
            "extraNotes": "支持同城跨区，节假日通用"
          },
          "entries": [
            {
              "city": "上海",
              "stationName": "上海浦东国际机场",
              "stationCode": "PVG",
              "supportedAreas": "徐汇区、静安区、黄浦区",
              "excludedAreas": "崇明区, 金山区",
              "distanceLimitKm": "65公里",
              "vehicleTypes": "舒适型/豪华型"
            }
          ]
        }
        """
        let singleTransport = SequencedMockTransport(responses: [.success(AIChatResponse(content: driftedJSON))])
        let driftedResult = try await TravelBenefitRuleCodec.extract(
            kind: .transfer,
            text: "上海接送机规则",
            transport: singleTransport
        )
        #expect(driftedResult.warnings.isEmpty)
        #expect(driftedResult.failedChunkCount == 0)
        #expect(driftedResult.rules.defaultDistanceLimitKm == 65)
        #expect(driftedResult.rules.freeWaitMinutes == 60)
        #expect(driftedResult.rules.vehicleTypes == ["舒适型", "商务型"])
        #expect(driftedResult.rules.extraNotes == ["支持同城跨区，节假日通用"])

        let sh = try #require(driftedResult.transfers.first)
        #expect(sh.supportedAreas == ["徐汇区", "静安区", "黄浦区"])
        #expect(sh.excludedAreas == ["崇明区", "金山区"])
        #expect(sh.distanceLimitKm == 65)
        #expect(sh.vehicleTypes == ["舒适型", "豪华型"])

        // Multi-chunk text (> 2,600 chars) where chunk 1 succeeds, chunk 2 is truncated, and chunk 3 has invalid JSON.
        let longText = Array(repeating: "上海：浦东机场（支持徐汇、静安，不含崇明，限65公里）。", count: 220).joined(separator: "\n")
        let multiTransport = SequencedMockTransport(responses: [
            .success(AIChatResponse(content: driftedJSON, finishReason: "stop")),
            .success(AIChatResponse(content: #"{"rules": {}, "entries": [{"city": "北京""#, finishReason: "length")),
            .success(AIChatResponse(content: "not valid json at all", finishReason: "stop")),
        ])
        let multiResult = try await TravelBenefitRuleCodec.extract(
            kind: .transfer,
            text: longText,
            transport: multiTransport
        )
        #expect(multiResult.totalChunkCount >= 3)
        #expect(multiResult.transfers.count == 1)
        #expect(multiResult.truncatedChunkCount >= 1)
        #expect(multiResult.failedChunkCount >= 2)
        #expect(multiResult.hasIncompleteChunks)
        #expect(multiResult.warnings.contains(where: { $0.contains("截断") }))
        #expect(multiResult.warnings.contains(where: { $0.contains("解码失败") }))
    }

    // MARK: - 9. Preserve Richer Deterministic Extraction on Partial AI Result

    @Test("Partial AI output never overwrites a richer deterministic extraction and surfaces warnings")
    func partialAIResultPreservesDeterministicEntries() async throws {
        let prose = """
        上海：浦东机场（支持徐汇、静安，不含崇明，限65公里）
        北京：首都机场（支持朝阳、海淀，不含延庆，限60公里）
        深圳：宝安机场（支持南山、福田，不含大鹏，限60公里）
        """
        let partialAIJSON = """
        {
          "rules": { "bookingLeadTime": "提前 4 小时预约" },
          "entries": [
            {
              "city": "深圳",
              "stationName": "深圳宝安国际机场",
              "stationCode": "SZX",
              "supportedAreas": ["南山区", "福田区", "宝安区"],
              "excludedAreas": ["大鹏新区"],
              "distanceLimitKm": 60
            }
          ]
        }
        """
        let transport = SequencedMockTransport(responses: [
            .success(AIChatResponse(content: partialAIJSON, finishReason: "length"))
        ])

        let draft = await TravelBenefitDocumentParser.parse(
            kind: .transfer,
            source: .pasted(text: prose, imageData: nil),
            issuerHint: "招商银行",
            aiTransport: transport
        )

        // All 3 cities survive: SZX enriched by AI + PVG and PEK preserved from deterministic parser.
        #expect(draft.transfers.count == 3)
        #expect(Set(draft.transfers.compactMap(\.stationCode)) == ["PVG", "PEK", "SZX"])
        let szx = try #require(draft.transfers.first(where: { $0.stationCode == "SZX" }))
        #expect(szx.supportedAreas.contains("宝安区"))
        #expect(draft.warnings.contains(where: { $0.contains("截断") }))
        #expect(draft.warnings.contains(where: { $0.contains("已合并保留离线识别条目") }))
    }

    // MARK: - 10. Link Preservation on PDF Re-Import & Non-Destructive Incremental Merge

    @Test("Repository preserves links on empty replace re-import and merges incremental fields non-destructively")
    func linkPreservationAndNonDestructiveIncrementalMerge() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = TravelBenefitRepository(container: container)

        // --- Lounge program ---
        let loungeProgram = TravelProgramRecord(
            kind: .lounge,
            issuer: "中国农业银行",
            programName: "精粹白 · 机场贵宾厅",
            provider: "自营",
            linkedHoldingIds: ["card-abc-1"],
            linkedEntitlementIds: ["ent-abc-lounge"]
        )
        let initialLounge = TravelLoungeEntryRecord(
            programId: loungeProgram.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            terminal: "T2",
            loungeName: "73号登机口贵宾厅",
            locationDetail: "安检后国内出发左转50米",
            securityArea: .airside,
            domesticOrInternational: "国内",
            openHours: "06:00-22:00",
            features: ["热食", "淋浴"],
            guestRule: "免费携伴1人",
            notes: "需出示礼券码"
        )
        _ = try repo.importProgram(program: loungeProgram, loungeEntries: [initialLounge], mode: .replaceProgram)

        // Incremental lounge patch omits openHours, guestRule, locationDetail, features, securityArea, notes
        let loungePatch = TravelLoungeEntryRecord(
            programId: loungeProgram.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            terminal: "T2",
            loungeName: "73号登机口贵宾厅",
            domesticOrInternational: "国内/国际"
        )
        let loungePatchProgram = TravelProgramRecord(
            kind: .lounge,
            issuer: "中国农业银行",
            programName: "精粹白 · 机场贵宾厅"
        )
        _ = try repo.importProgram(program: loungePatchProgram, loungeEntries: [loungePatch], mode: .mergeIncremental)

        let mergedLounge = try #require(try repo.fetchSnapshot().lounges.first)
        #expect(mergedLounge.domesticOrInternational == "国内/国际")
        #expect(mergedLounge.openHours == "06:00-22:00")
        #expect(mergedLounge.guestRule == "免费携伴1人")
        #expect(mergedLounge.locationDetail == "安检后国内出发左转50米")
        #expect(mergedLounge.securityArea == .airside)
        #expect(mergedLounge.features == ["热食", "淋浴"])
        #expect(mergedLounge.notes == "需出示礼券码")

        // Full PDF re-import with empty links preserves existing links by default
        let reimportProgram = TravelProgramRecord(
            kind: .lounge,
            issuer: "中国农业银行",
            programName: "精粹白 · 机场贵宾厅",
            sourceFilename: "abc-lounge-2026-v2.pdf"
        )
        let reimported = try repo.importProgram(
            program: reimportProgram,
            loungeEntries: [initialLounge],
            mode: .replaceProgram
        )
        #expect(reimported.program.linkedHoldingIds == ["card-abc-1"])
        #expect(reimported.program.linkedEntitlementIds == ["ent-abc-lounge"])

        // Explicit clearing works when preserveExistingLinksWhenEmpty == false
        let cleared = try repo.importProgram(
            program: reimportProgram,
            loungeEntries: [initialLounge],
            mode: .replaceProgram,
            preserveExistingLinksWhenEmpty: false
        )
        #expect(cleared.program.linkedHoldingIds.isEmpty)
        #expect(cleared.program.linkedEntitlementIds.isEmpty)

        // --- Transfer program non-destructive incremental merge ---
        let transferProgram = TravelProgramRecord(
            kind: .transfer,
            issuer: "招商银行",
            programName: "经典白 · 接送机",
            linkedHoldingIds: ["card-cmb-1"],
            linkedEntitlementIds: ["ent-cmb-1"]
        )
        let initialTransfer = TravelTransferEntryRecord(
            programId: transferProgram.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            supportedAreas: ["徐汇区", "静安区"],
            excludedAreas: ["崇明区", "金山区"],
            distanceLimitKm: 65,
            vehicleTypes: ["舒适型", "商务型"],
            bookingLeadTime: "提前6小时",
            surchargeNote: "超里程8元/公里",
            notes: "含高速费"
        )
        _ = try repo.importProgram(program: transferProgram, transferEntries: [initialTransfer], mode: .replaceProgram)

        // Incremental snippet only updates supportedAreas, omitting excludedAreas, distanceLimitKm, vehicleTypes, notes
        let transferPatch = TravelTransferEntryRecord(
            programId: transferProgram.id,
            city: "上海",
            stationName: "上海浦东国际机场",
            supportedAreas: ["徐汇区", "静安区", "长宁区"]
        )
        _ = try repo.importProgram(
            program: TravelProgramRecord(kind: .transfer, issuer: "招商银行", programName: "经典白 · 接送机"),
            transferEntries: [transferPatch],
            mode: .mergeIncremental
        )

        let mergedTransfer = try #require(try repo.fetchSnapshot().transfers.first)
        #expect(mergedTransfer.supportedAreas == ["徐汇区", "静安区", "长宁区"])
        #expect(mergedTransfer.excludedAreas == ["崇明区", "金山区"])
        #expect(mergedTransfer.distanceLimitKm == 65)
        #expect(mergedTransfer.vehicleTypes == ["舒适型", "商务型"])
        #expect(mergedTransfer.bookingLeadTime == "提前6小时")
        #expect(mergedTransfer.surchargeNote == "超里程8元/公里")
        #expect(mergedTransfer.notes == "含高速费")
    }

    // MARK: - 11. Preview Rule Clearing

    @Test("Clearing erroneously parsed vehicleTypes or distanceLimitKm in preview saves empty/nil instead of falling back")
    func clearingParsedPreviewRulesDoesNotRevertToBase() {
        let base = TravelProgramRules(
            bookingLeadTime: "提前 6 小时预约",
            cancellationPolicy: "用车前 4 小时免费取消",
            vehicleTypes: ["经济型"],
            defaultDistanceLimitKm: 500,
            freeWaitMinutes: 60,
            overageFee: "超里程 ¥8/公里"
        )

        // User cleared both bad fields
        let cleared = base.applyingPreviewEdits(
            TravelProgramRules.PreviewRuleEdits(
                kind: .transfer,
                bookingLeadTime: "提前 6 小时预约",
                cancellationPolicy: "",
                vehicleTypesText: "",
                vehicleTypesEdited: true,
                distanceLimitKmText: "",
                distanceLimitKmEdited: true
            )
        )
        #expect(cleared.vehicleTypes.isEmpty)
        #expect(cleared.defaultDistanceLimitKm == nil)
        #expect(cleared.cancellationPolicy == nil)
        #expect(cleared.freeWaitMinutes == 60)
        #expect(cleared.overageFee == "超里程 ¥8/公里")

        // Untouched fields keep parsed defaults
        let untouched = base.applyingPreviewEdits(
            TravelProgramRules.PreviewRuleEdits(
                kind: .transfer,
                bookingLeadTime: "提前 6 小时预约",
                cancellationPolicy: "用车前 4 小时免费取消",
                vehicleTypesText: "经济型",
                vehicleTypesEdited: false,
                distanceLimitKmText: "500",
                distanceLimitKmEdited: false
            )
        )
        #expect(untouched.vehicleTypes == ["经济型"])
        #expect(untouched.defaultDistanceLimitKm == 500)
    }

    // MARK: - 12. Dead Card / Entitlement Link Pruning

    @Test("TravelProgramRecord.pruneLinks strips inactive and deleted holding/entitlement IDs cleanly")
    func pruneDeadLinksRemovesStaleIDs() {
        let program = TravelProgramRecord(
            kind: .lounge,
            issuer: "招商银行",
            programName: "经典白 · 贵宾厅",
            linkedHoldingIds: ["card-active", "card-deleted", "card-inactive"],
            linkedEntitlementIds: ["ent-active", "ent-deleted"]
        )

        let pruned = program.prunedLinks(
            validHoldingIds: ["card-active", "card-other"],
            validEntitlementIds: ["ent-active"]
        )
        #expect(pruned.holdingIds == ["card-active"])
        #expect(pruned.entitlementIds == ["ent-active"])

        // When every previously linked holding/entitlement has been removed, phantom counts drop to 0.
        let allDead = program.prunedLinks(validHoldingIds: [], validEntitlementIds: [])
        #expect(allDead.holdingIds.isEmpty)
        #expect(allDead.entitlementIds.isEmpty)
    }

    // MARK: - Minimal Stored ZIP Helper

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

            appendUInt32(&out, 0x04034b50)
            appendUInt16(&out, 20)
            appendUInt16(&out, 0)
            appendUInt16(&out, 0)
            appendUInt16(&out, 0)
            appendUInt16(&out, 0)
            appendUInt32(&out, 0)
            appendUInt32(&out, size)
            appendUInt32(&out, size)
            appendUInt16(&out, UInt16(nameData.count))
            appendUInt16(&out, 0)
            out.append(nameData)
            out.append(body)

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
