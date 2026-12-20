import DealRadarCore
import Foundation

// MARK: - AI Extraction Drafts (Shared with Document Parser & UI Preview)

public struct TravelLoungeDraft: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var countryRegion: String
    public var city: String
    public var stationName: String
    public var stationCode: String?
    public var stationKind: TravelStationKind
    public var terminal: String?
    public var loungeName: String
    public var locationDetail: String?
    public var securityArea: TravelLoungeArea
    public var domesticOrInternational: String?
    public var openHours: String?
    public var features: [String]
    public var guestRule: String?
    public var notes: String?

    public init(
        id: String = UUID().uuidString,
        countryRegion: String = "中国内地",
        city: String,
        stationName: String,
        stationCode: String? = nil,
        stationKind: TravelStationKind? = nil,
        terminal: String? = nil,
        loungeName: String,
        locationDetail: String? = nil,
        securityArea: TravelLoungeArea = .unknown,
        domesticOrInternational: String? = nil,
        openHours: String? = nil,
        features: [String] = [],
        guestRule: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        let cleanCity = TravelLocationCatalog.normalizeCity(city, stationName: stationName)
        self.city = cleanCity
        self.stationName = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitCountry = countryRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.countryRegion = (explicitCountry.isEmpty || explicitCountry == "中国内地")
            ? TravelLocationCatalog.inferCountryRegion(city: cleanCity, stationName: self.stationName)
            : explicitCountry
        let explicitCode = stationCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.stationCode = (explicitCode?.isEmpty == false)
            ? explicitCode
            : TravelLocationCatalog.inferStationCode(city: cleanCity, stationName: self.stationName)
        self.stationKind = stationKind ?? TravelLocationCatalog.inferStationKind(stationName: self.stationName)
        self.terminal = terminal?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.loungeName = loungeName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.locationDetail = locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.securityArea = securityArea
        self.domesticOrInternational = domesticOrInternational?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.openHours = openHours?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.features = features.compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        self.guestRule = guestRule?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    public func toRecord(programId: String, now: String = ISO8601Timestamp.string()) -> TravelLoungeEntryRecord {
        TravelLoungeEntryRecord(
            programId: programId,
            countryRegion: countryRegion,
            city: city,
            stationName: stationName,
            stationCode: stationCode,
            stationKind: stationKind,
            terminal: terminal,
            loungeName: loungeName,
            locationDetail: locationDetail,
            securityArea: securityArea,
            domesticOrInternational: domesticOrInternational,
            openHours: openHours,
            features: features,
            guestRule: guestRule,
            notes: notes,
            updatedAt: now
        )
    }
}

public struct TravelTransferDraft: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var countryRegion: String
    public var city: String
    public var stationName: String
    public var stationCode: String?
    public var stationKind: TravelStationKind
    public var supportedAreas: [String]
    public var excludedAreas: [String]
    public var distanceLimitKm: Int?
    public var vehicleTypes: [String]
    public var bookingLeadTime: String?
    public var surchargeNote: String?
    public var notes: String?

    public init(
        id: String = UUID().uuidString,
        countryRegion: String = "中国内地",
        city: String,
        stationName: String,
        stationCode: String? = nil,
        stationKind: TravelStationKind? = nil,
        supportedAreas: [String] = [],
        excludedAreas: [String] = [],
        distanceLimitKm: Int? = nil,
        vehicleTypes: [String] = [],
        bookingLeadTime: String? = nil,
        surchargeNote: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        let cleanCity = TravelLocationCatalog.normalizeCity(city, stationName: stationName)
        self.city = cleanCity
        self.stationName = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitCountry = countryRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.countryRegion = (explicitCountry.isEmpty || explicitCountry == "中国内地")
            ? TravelLocationCatalog.inferCountryRegion(city: cleanCity, stationName: self.stationName)
            : explicitCountry
        let explicitCode = stationCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.stationCode = (explicitCode?.isEmpty == false)
            ? explicitCode
            : TravelLocationCatalog.inferStationCode(city: cleanCity, stationName: self.stationName)
        self.stationKind = stationKind ?? TravelLocationCatalog.inferStationKind(stationName: self.stationName)
        self.supportedAreas = supportedAreas.compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        self.excludedAreas = excludedAreas.compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        self.distanceLimitKm = distanceLimitKm.flatMap { $0 > 0 ? $0 : nil }
        self.vehicleTypes = vehicleTypes.compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        self.bookingLeadTime = bookingLeadTime?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.surchargeNote = surchargeNote?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    public func toRecord(programId: String, now: String = ISO8601Timestamp.string()) -> TravelTransferEntryRecord {
        TravelTransferEntryRecord(
            programId: programId,
            countryRegion: countryRegion,
            city: city,
            stationName: stationName,
            stationCode: stationCode,
            stationKind: stationKind,
            supportedAreas: supportedAreas,
            excludedAreas: excludedAreas,
            distanceLimitKm: distanceLimitKm,
            vehicleTypes: vehicleTypes,
            bookingLeadTime: bookingLeadTime,
            surchargeNote: surchargeNote,
            notes: notes,
            updatedAt: now
        )
    }
}

public struct TravelAIExtractionResult: Sendable {
    public var lounges: [TravelLoungeDraft]
    public var transfers: [TravelTransferDraft]
    public var rules: TravelProgramRules

    public init(
        lounges: [TravelLoungeDraft] = [],
        transfers: [TravelTransferDraft] = [],
        rules: TravelProgramRules = TravelProgramRules()
    ) {
        self.lounges = lounges
        self.transfers = transfers
        self.rules = rules
    }
}

// MARK: - Local oMLX Codec for Travel Benefit Rules & Unstructured Lists

public enum TravelBenefitRuleCodec {
    private static let chunkCharLimit = 2_600

    private static let transferSystemPrompt = """
    你是银行信用卡「接送机/接送站」规则结构化整理助手。请严格根据输入内容提取结构化 JSON，禁止编造输入中未出现的城市、机场、行政区或限制数字。
    输出必须是纯 JSON 对象，结构如下：
    {
      "rules": {
        "bookingLeadTime": "提前几小时预约或null",
        "cancellationPolicy": "取消规则或null",
        "vehicleTypes": ["舒适型", "商务型"],
        "defaultDistanceLimitKm": 65,
        "freeWaitMinutes": 60,
        "overageFee": "超里程收费或null",
        "pointsCostNote": "扣点/次数说明或null",
        "extraNotes": ["其他重要规则要点"]
      },
      "entries": [
        {
          "countryRegion": "中国内地",
          "city": "上海",
          "stationName": "上海浦东国际机场",
          "stationCode": "PVG",
          "stationKind": "airport",
          "supportedAreas": ["徐汇区", "静安区", "浦东新区(外环内)"],
          "excludedAreas": ["崇明区", "金山区"],
          "distanceLimitKm": 65,
          "vehicleTypes": [],
          "bookingLeadTime": null,
          "surchargeNote": null,
          "notes": null
        }
      ]
    }
    注意：
    - 若同一城市支持多个机场/高铁站（如上海支持浦东机场和虹桥机场），请拆分为多条 entries。
    - stationKind 只能是 "airport" 或 "train_station"。
    - 支持区域与不含区域请尽量按区县/范围拆成字符串数组。
    """

    private static let loungeSystemPrompt = """
    你是银行信用卡「机场/高铁贵宾厅」名录与规则整理助手。请严格根据输入内容提取结构化 JSON，禁止编造输入中未出现的机场、航站楼或贵宾厅名称。
    输出必须是纯 JSON 对象，结构如下：
    {
      "rules": {
        "guestPolicy": "携伴规则或null",
        "pointsCostNote": "扣点/扣次规则或null",
        "bookingLeadTime": "预约要求或null",
        "extraNotes": ["其他重要准入规则"]
      },
      "entries": [
        {
          "countryRegion": "中国内地",
          "city": "上海",
          "stationName": "上海浦东国际机场",
          "stationCode": "PVG",
          "stationKind": "airport",
          "terminal": "T2",
          "loungeName": "73号登机口贵宾厅",
          "locationDetail": "安检后左转50米",
          "securityArea": "airside",
          "domesticOrInternational": "国内",
          "openHours": "06:00-22:00",
          "features": ["热食", "独立安检通道"],
          "guestRule": null,
          "notes": null
        }
      ]
    }
    注意：
    - stationKind 只能是 "airport" 或 "train_station"。
    - securityArea 只能是 "airside"（安检后）、"landside"（安检前）或 "unknown"。
    """

    private struct RawRules: Decodable {
        let bookingLeadTime: String?
        let cancellationPolicy: String?
        let guestPolicy: String?
        let vehicleTypes: [String]?
        let defaultDistanceLimitKm: Int?
        let freeWaitMinutes: Int?
        let overageFee: String?
        let pointsCostNote: String?
        let extraNotes: [String]?

        func toModel() -> TravelProgramRules {
            TravelProgramRules(
                bookingLeadTime: bookingLeadTime,
                cancellationPolicy: cancellationPolicy,
                guestPolicy: guestPolicy,
                vehicleTypes: vehicleTypes ?? [],
                defaultDistanceLimitKm: defaultDistanceLimitKm,
                freeWaitMinutes: freeWaitMinutes,
                overageFee: overageFee,
                pointsCostNote: pointsCostNote,
                extraNotes: extraNotes ?? []
            )
        }
    }

    private struct RawTransferItem: Decodable {
        let countryRegion: String?
        let city: String?
        let stationName: String?
        let stationCode: String?
        let stationKind: String?
        let supportedAreas: [String]?
        let excludedAreas: [String]?
        let distanceLimitKm: Int?
        let vehicleTypes: [String]?
        let bookingLeadTime: String?
        let surchargeNote: String?
        let notes: String?
    }

    private struct RawTransferPayload: Decodable {
        let rules: RawRules?
        let entries: [RawTransferItem]?
    }

    private struct RawLoungeItem: Decodable {
        let countryRegion: String?
        let city: String?
        let stationName: String?
        let stationCode: String?
        let stationKind: String?
        let terminal: String?
        let loungeName: String?
        let locationDetail: String?
        let securityArea: String?
        let domesticOrInternational: String?
        let openHours: String?
        let features: [String]?
        let guestRule: String?
        let notes: String?
    }

    private struct RawLoungePayload: Decodable {
        let rules: RawRules?
        let entries: [RawLoungeItem]?
    }

    public static func extract(
        kind: TravelBenefitKind,
        text: String,
        imageData: Data? = nil,
        issuerHint: String? = nil,
        transport: any AIInferenceTransport
    ) async throws -> TravelAIExtractionResult {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chunks: [String]
        if trimmedText.isEmpty {
            chunks = [""]
        } else {
            chunks = splitIntoChunks(trimmedText, limit: chunkCharLimit)
        }

        var mergedRules = TravelProgramRules()
        var lounges: [TravelLoungeDraft] = []
        var transfers: [TravelTransferDraft] = []

        for (index, chunk) in chunks.enumerated() {
            let promptPrefix = issuerHint.map { "银行/机构：\($0)\n" } ?? ""
            let userText = "\(promptPrefix)\(chunk.isEmpty ? "请解析附图中的\(kind.title)支持清单与规则。" : chunk)"
            let content: ChatMessageContent
            if index == 0, let imageData {
                let encoded = VisionPosterAnalyzer.vlmEncodedImage(from: imageData)
                content = .multimodalImageAndText(imageBase64: encoded.data.base64EncodedString(), text: userText, mimeType: encoded.mimeType)
            } else {
                content = .text(userText)
            }

            let req = AIChatRequest(
                systemPrompt: kind == .transfer ? transferSystemPrompt : loungeSystemPrompt,
                userContent: content,
                jsonSchema: nil,
                schemaName: kind == .transfer ? "travel_transfer_extract" : "travel_lounge_extract",
                thinkingBudget: nil,
                maxTokens: 2048,
                temperature: 0.0
            )
            let resp = try await transport.send(req)
            let jsonString = extractJSONObject(from: OMLXClient.stripThinkingBlocks(resp.content))
            guard let data = jsonString.data(using: .utf8) else { continue }

            switch kind {
            case .transfer:
                if let decoded = try? JSONDecoder().decode(RawTransferPayload.self, from: data) {
                    if let r = decoded.rules {
                        mergedRules = mergedRules.merged(with: r.toModel())
                    }
                    for item in decoded.entries ?? [] {
                        let station = (item.stationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let city = TravelLocationCatalog.normalizeCity(item.city ?? "", stationName: station)
                        guard !city.isEmpty || !station.isEmpty else { continue }
                        let resolvedStation = station.isEmpty ? "\(city)机场" : station
                        let kindVal: TravelStationKind? = item.stationKind == "train_station" ? .trainStation : (item.stationKind == "airport" ? .airport : nil)
                        transfers.append(TravelTransferDraft(
                            countryRegion: item.countryRegion ?? "中国内地",
                            city: city.isEmpty ? resolvedStation : city,
                            stationName: resolvedStation,
                            stationCode: item.stationCode,
                            stationKind: kindVal,
                            supportedAreas: item.supportedAreas ?? [],
                            excludedAreas: item.excludedAreas ?? [],
                            distanceLimitKm: item.distanceLimitKm,
                            vehicleTypes: item.vehicleTypes ?? [],
                            bookingLeadTime: item.bookingLeadTime,
                            surchargeNote: item.surchargeNote,
                            notes: item.notes
                        ))
                    }
                }

            case .lounge:
                if let decoded = try? JSONDecoder().decode(RawLoungePayload.self, from: data) {
                    if let r = decoded.rules {
                        mergedRules = mergedRules.merged(with: r.toModel())
                    }
                    for item in decoded.entries ?? [] {
                        let station = (item.stationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let loungeName = (item.loungeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let city = TravelLocationCatalog.normalizeCity(item.city ?? "", stationName: station)
                        guard !loungeName.isEmpty || !station.isEmpty else { continue }
                        let resolvedStation = station.isEmpty ? "\(city)机场" : station
                        let resolvedLounge = loungeName.isEmpty ? "\(resolvedStation)贵宾厅" : loungeName
                        let area: TravelLoungeArea = switch item.securityArea?.lowercased() {
                        case "airside", "安检后": .airside
                        case "landside", "安检前": .landside
                        default: .unknown
                        }
                        let kindVal: TravelStationKind? = item.stationKind == "train_station" ? .trainStation : (item.stationKind == "airport" ? .airport : nil)
                        lounges.append(TravelLoungeDraft(
                            countryRegion: item.countryRegion ?? "中国内地",
                            city: city.isEmpty ? resolvedStation : city,
                            stationName: resolvedStation,
                            stationCode: item.stationCode,
                            stationKind: kindVal,
                            terminal: item.terminal,
                            loungeName: resolvedLounge,
                            locationDetail: item.locationDetail,
                            securityArea: area,
                            domesticOrInternational: item.domesticOrInternational,
                            openHours: item.openHours,
                            features: item.features ?? [],
                            guestRule: item.guestRule,
                            notes: item.notes
                        ))
                    }
                }
            }
        }

        return TravelAIExtractionResult(lounges: lounges, transfers: transfers, rules: mergedRules)
    }

    static func splitIntoChunks(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        let lines = text.components(separatedBy: .newlines)
        var chunks: [String] = []
        var current = ""
        for line in lines {
            if !current.isEmpty && current.count + line.count + 1 > limit {
                chunks.append(current)
                current = line
            } else {
                current = current.isEmpty ? line : "\(current)\n\(line)"
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}") else {
            return trimmed
        }
        return String(trimmed[start...end])
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
