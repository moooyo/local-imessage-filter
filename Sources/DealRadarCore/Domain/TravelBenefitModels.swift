import Foundation
import GRDB

// MARK: - Travel Benefit Enums & Structured Rules

public enum TravelBenefitKind: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case transfer
    case lounge

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .transfer: return "接送机"
        case .lounge: return "贵宾厅"
        }
    }
}

public enum TravelStationKind: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case airport
    case trainStation = "train_station"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .airport: return "机场"
        case .trainStation: return "高铁站"
        }
    }
}

public enum TravelLoungeArea: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case airside
    case landside
    case unknown

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .airside: return "安检后"
        case .landside: return "安检前"
        case .unknown: return "未注明"
        }
    }
}

public enum TravelImportMode: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case replaceProgram = "replace_program"
    case mergeIncremental = "merge_incremental"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .replaceProgram: return "覆盖该渠道旧规则"
        case .mergeIncremental: return "按城市 / 站点增量合并"
        }
    }
}

public struct TravelProgramRules: Codable, Hashable, Sendable {
    public var bookingLeadTime: String?
    public var cancellationPolicy: String?
    public var guestPolicy: String?
    public var vehicleTypes: [String]
    public var defaultDistanceLimitKm: Int?
    public var freeWaitMinutes: Int?
    public var overageFee: String?
    public var pointsCostNote: String?
    public var extraNotes: [String]

    public init(
        bookingLeadTime: String? = nil,
        cancellationPolicy: String? = nil,
        guestPolicy: String? = nil,
        vehicleTypes: [String] = [],
        defaultDistanceLimitKm: Int? = nil,
        freeWaitMinutes: Int? = nil,
        overageFee: String? = nil,
        pointsCostNote: String? = nil,
        extraNotes: [String] = []
    ) {
        self.bookingLeadTime = Self.clean(bookingLeadTime)
        self.cancellationPolicy = Self.clean(cancellationPolicy)
        self.guestPolicy = Self.clean(guestPolicy)
        self.vehicleTypes = Self.cleanList(vehicleTypes)
        self.defaultDistanceLimitKm = defaultDistanceLimitKm.flatMap { $0 > 0 ? $0 : nil }
        self.freeWaitMinutes = freeWaitMinutes.flatMap { $0 > 0 ? $0 : nil }
        self.overageFee = Self.clean(overageFee)
        self.pointsCostNote = Self.clean(pointsCostNote)
        self.extraNotes = Self.cleanList(extraNotes)
    }

    public var isEmpty: Bool {
        bookingLeadTime == nil
            && cancellationPolicy == nil
            && guestPolicy == nil
            && vehicleTypes.isEmpty
            && defaultDistanceLimitKm == nil
            && freeWaitMinutes == nil
            && overageFee == nil
            && pointsCostNote == nil
            && extraNotes.isEmpty
    }

    public func merged(with incoming: TravelProgramRules) -> TravelProgramRules {
        TravelProgramRules(
            bookingLeadTime: incoming.bookingLeadTime ?? bookingLeadTime,
            cancellationPolicy: incoming.cancellationPolicy ?? cancellationPolicy,
            guestPolicy: incoming.guestPolicy ?? guestPolicy,
            vehicleTypes: incoming.vehicleTypes.isEmpty ? vehicleTypes : Self.cleanList(vehicleTypes + incoming.vehicleTypes),
            defaultDistanceLimitKm: incoming.defaultDistanceLimitKm ?? defaultDistanceLimitKm,
            freeWaitMinutes: incoming.freeWaitMinutes ?? freeWaitMinutes,
            overageFee: incoming.overageFee ?? overageFee,
            pointsCostNote: incoming.pointsCostNote ?? pointsCostNote,
            extraNotes: Self.cleanList(extraNotes + incoming.extraNotes)
        )
    }

    public struct PreviewRuleEdits: Sendable {
        public var kind: TravelBenefitKind
        public var bookingLeadTime: String
        public var cancellationPolicy: String
        public var guestPolicy: String
        public var pointsCostNote: String
        public var vehicleTypesText: String
        public var vehicleTypesEdited: Bool
        public var distanceLimitKmText: String
        public var distanceLimitKmEdited: Bool

        public init(
            kind: TravelBenefitKind,
            bookingLeadTime: String = "",
            cancellationPolicy: String = "",
            guestPolicy: String = "",
            pointsCostNote: String = "",
            vehicleTypesText: String = "",
            vehicleTypesEdited: Bool = false,
            distanceLimitKmText: String = "",
            distanceLimitKmEdited: Bool = false
        ) {
            self.kind = kind
            self.bookingLeadTime = bookingLeadTime
            self.cancellationPolicy = cancellationPolicy
            self.guestPolicy = guestPolicy
            self.pointsCostNote = pointsCostNote
            self.vehicleTypesText = vehicleTypesText
            self.vehicleTypesEdited = vehicleTypesEdited
            self.distanceLimitKmText = distanceLimitKmText
            self.distanceLimitKmEdited = distanceLimitKmEdited
        }
    }

    /// Applies user edits from the import preview form. When `vehicleTypesEdited` or
    /// `distanceLimitKmEdited` is true, clearing a field persists `[]` / `nil` instead of
    /// silently reverting to the parsed baseline value.
    public func applyingPreviewEdits(_ edits: PreviewRuleEdits) -> TravelProgramRules {
        let parsedVehicles = edits.vehicleTypesText
            .components(separatedBy: CharacterSet(charactersIn: "、，,/; "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedDistance = edits.distanceLimitKmText.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedVehicles: [String]
        let resolvedDistance: Int?
        let resolvedBookingLead: String?
        let resolvedCancelPolicy: String?
        let resolvedGuestPolicy: String?
        let resolvedPointsCost: String?

        switch edits.kind {
        case .transfer:
            resolvedVehicles = edits.vehicleTypesEdited
                ? parsedVehicles
                : (parsedVehicles.isEmpty ? vehicleTypes : parsedVehicles)
            if edits.distanceLimitKmEdited {
                resolvedDistance = trimmedDistance.isEmpty ? nil : Int(trimmedDistance)
            } else {
                resolvedDistance = Int(trimmedDistance) ?? defaultDistanceLimitKm
            }
            resolvedBookingLead = edits.bookingLeadTime
            resolvedCancelPolicy = edits.cancellationPolicy
            resolvedGuestPolicy = guestPolicy
            resolvedPointsCost = pointsCostNote

        case .lounge:
            resolvedVehicles = edits.vehicleTypesEdited ? parsedVehicles : vehicleTypes
            resolvedDistance = edits.distanceLimitKmEdited
                ? (trimmedDistance.isEmpty ? nil : Int(trimmedDistance))
                : defaultDistanceLimitKm
            resolvedBookingLead = bookingLeadTime
            resolvedCancelPolicy = cancellationPolicy
            resolvedGuestPolicy = edits.guestPolicy
            resolvedPointsCost = edits.pointsCostNote
        }

        return TravelProgramRules(
            bookingLeadTime: resolvedBookingLead,
            cancellationPolicy: resolvedCancelPolicy,
            guestPolicy: resolvedGuestPolicy,
            vehicleTypes: resolvedVehicles,
            defaultDistanceLimitKm: resolvedDistance,
            freeWaitMinutes: freeWaitMinutes,
            overageFee: overageFee,
            pointsCostNote: resolvedPointsCost,
            extraNotes: extraNotes
        )
    }

    private static func clean(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private static func cleanList(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items {
            let t = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seen.insert(t).inserted else { continue }
            out.append(t)
        }
        return out
    }
}

// MARK: - GRDB Records (`travel_programs`, `travel_lounge_entries`, `travel_transfer_entries`)

public struct TravelProgramRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "travel_programs"

    public var id: String
    public var kind: TravelBenefitKind
    public var issuer: String
    public var canonicalIssuer: String
    public var programName: String
    public var provider: String?
    public var linkedHoldingIdsJSON: String
    public var linkedEntitlementIdsJSON: String
    public var rulesJSON: String
    public var sourceFilename: String?
    public var sourceNotes: String?
    public var createdAt: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case issuer
        case canonicalIssuer = "canonical_issuer"
        case programName = "program_name"
        case provider
        case linkedHoldingIdsJSON = "linked_holding_ids_json"
        case linkedEntitlementIdsJSON = "linked_entitlement_ids_json"
        case rulesJSON = "rules_json"
        case sourceFilename = "source_filename"
        case sourceNotes = "source_notes"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        kind: TravelBenefitKind,
        issuer: String,
        canonicalIssuer: String? = nil,
        programName: String,
        provider: String? = nil,
        linkedHoldingIds: [String] = [],
        linkedEntitlementIds: [String] = [],
        rules: TravelProgramRules = TravelProgramRules(),
        sourceFilename: String? = nil,
        sourceNotes: String? = nil,
        createdAt: String = ISO8601Timestamp.string(),
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.kind = kind
        self.issuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        self.canonicalIssuer = canonicalIssuer ?? IssuerRegistry.canonicalName(for: self.issuer)
        self.programName = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = (trimmedProvider?.isEmpty == false) ? trimmedProvider : nil
        self.linkedHoldingIdsJSON = CoreJSON.encode(Array(Set(linkedHoldingIds)).sorted())
        self.linkedEntitlementIdsJSON = CoreJSON.encode(Array(Set(linkedEntitlementIds)).sorted())
        self.rulesJSON = rules.isEmpty ? "{}" : CoreJSON.encode(rules)
        let trimmedFile = sourceFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceFilename = (trimmedFile?.isEmpty == false) ? trimmedFile : nil
        let trimmedNotes = sourceNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var linkedHoldingIds: [String] {
        get { CoreJSON.decode([String].self, from: linkedHoldingIdsJSON, default: []) }
        set { linkedHoldingIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var linkedEntitlementIds: [String] {
        get { CoreJSON.decode([String].self, from: linkedEntitlementIdsJSON, default: []) }
        set { linkedEntitlementIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var rules: TravelProgramRules {
        get {
            if rulesJSON == "{}" || rulesJSON.isEmpty { return TravelProgramRules() }
            return CoreJSON.decode(TravelProgramRules.self, from: rulesJSON, default: TravelProgramRules())
        }
        set { rulesJSON = newValue.isEmpty ? "{}" : CoreJSON.encode(newValue) }
    }

    public var displayTitle: String {
        if let provider, !provider.isEmpty, !programName.contains(provider) {
            return "\(programName)（\(provider)）"
        }
        return programName
    }

    /// Filters out inactive, deleted, or otherwise unavailable holding and entitlement IDs.
    public static func pruneLinks(
        holdingIds: some Sequence<String>,
        entitlementIds: some Sequence<String>,
        validHoldingIds: Set<String>,
        validEntitlementIds: Set<String>
    ) -> PrunedTravelProgramLinks {
        let keptHoldings = Array(Set(holdingIds).intersection(validHoldingIds)).sorted()
        let keptEntitlements = Array(Set(entitlementIds).intersection(validEntitlementIds)).sorted()
        return PrunedTravelProgramLinks(holdingIds: keptHoldings, entitlementIds: keptEntitlements)
    }

    public func prunedLinks(
        validHoldingIds: Set<String>,
        validEntitlementIds: Set<String>
    ) -> PrunedTravelProgramLinks {
        Self.pruneLinks(
            holdingIds: linkedHoldingIds,
            entitlementIds: linkedEntitlementIds,
            validHoldingIds: validHoldingIds,
            validEntitlementIds: validEntitlementIds
        )
    }
}

public struct PrunedTravelProgramLinks: Equatable, Sendable {
    public let holdingIds: [String]
    public let entitlementIds: [String]

    public init(holdingIds: [String], entitlementIds: [String]) {
        self.holdingIds = holdingIds
        self.entitlementIds = entitlementIds
    }
}

public struct TravelLoungeEntryRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "travel_lounge_entries"

    public var id: String
    public var programId: String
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
    public var featuresJSON: String
    public var guestRule: String?
    public var notes: String?
    public var dedupKey: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case programId = "program_id"
        case countryRegion = "country_region"
        case city
        case stationName = "station_name"
        case stationCode = "station_code"
        case stationKind = "station_kind"
        case terminal
        case loungeName = "lounge_name"
        case locationDetail = "location_detail"
        case securityArea = "security_area"
        case domesticOrInternational = "domestic_or_international"
        case openHours = "open_hours"
        case featuresJSON = "features_json"
        case guestRule = "guest_rule"
        case notes
        case dedupKey = "dedup_key"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        programId: String,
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
        notes: String? = nil,
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.programId = programId
        let trimmedCountry = countryRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.countryRegion = trimmedCountry.isEmpty ? "中国内地" : trimmedCountry
        let cleanCity = TravelLocationCatalog.normalizeCity(city, stationName: stationName)
        self.city = cleanCity
        self.stationName = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitCode = stationCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.stationCode = (explicitCode?.isEmpty == false)
            ? explicitCode
            : TravelLocationCatalog.inferStationCode(city: cleanCity, stationName: self.stationName)
        self.stationKind = stationKind ?? TravelLocationCatalog.inferStationKind(stationName: self.stationName)
        let trimmedTerminal = terminal?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.terminal = (trimmedTerminal?.isEmpty == false) ? trimmedTerminal : nil
        self.loungeName = loungeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLoc = locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.locationDetail = (trimmedLoc?.isEmpty == false) ? trimmedLoc : nil
        self.securityArea = securityArea
        let trimmedDom = domesticOrInternational?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.domesticOrInternational = (trimmedDom?.isEmpty == false) ? trimmedDom : nil
        let trimmedHours = openHours?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.openHours = (trimmedHours?.isEmpty == false) ? trimmedHours : nil
        var seenFeatures = Set<String>()
        let normalizedFeatures = features.compactMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seenFeatures.insert(t).inserted else { return nil }
            return t
        }
        self.featuresJSON = CoreJSON.encode(normalizedFeatures)
        let trimmedGuest = guestRule?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.guestRule = (trimmedGuest?.isEmpty == false) ? trimmedGuest : nil
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        self.dedupKey = Self.makeDedupKey(
            city: self.city,
            stationName: self.stationName,
            terminal: self.terminal,
            loungeName: self.loungeName
        )
        self.updatedAt = updatedAt
    }

    public var features: [String] {
        get { CoreJSON.decode([String].self, from: featuresJSON, default: []) }
        set { featuresJSON = CoreJSON.encode(newValue) }
    }

    public static func makeDedupKey(
        city: String,
        stationName: String,
        terminal: String?,
        loungeName: String
    ) -> String {
        [city, stationName, terminal ?? "", loungeName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "|")
    }

    /// Merges non-empty incoming fields onto `self` without wiping existing details
    /// when an incremental snippet omits them.
    public func mergedIncremental(with incoming: TravelLoungeEntryRecord, now: String) -> TravelLoungeEntryRecord {
        let resolvedCountry = (incoming.countryRegion.isEmpty || incoming.countryRegion == "中国内地")
            ? countryRegion
            : incoming.countryRegion
        var merged = TravelLoungeEntryRecord(
            id: id,
            programId: programId,
            countryRegion: resolvedCountry,
            city: incoming.city.isEmpty ? city : incoming.city,
            stationName: incoming.stationName.isEmpty ? stationName : incoming.stationName,
            stationCode: incoming.stationCode ?? stationCode,
            stationKind: incoming.stationKind,
            terminal: incoming.terminal ?? terminal,
            loungeName: incoming.loungeName.isEmpty ? loungeName : incoming.loungeName,
            locationDetail: incoming.locationDetail ?? locationDetail,
            securityArea: incoming.securityArea == .unknown ? securityArea : incoming.securityArea,
            domesticOrInternational: incoming.domesticOrInternational ?? domesticOrInternational,
            openHours: incoming.openHours ?? openHours,
            features: incoming.features.isEmpty ? features : incoming.features,
            guestRule: incoming.guestRule ?? guestRule,
            notes: incoming.notes ?? notes,
            updatedAt: now
        )
        merged.dedupKey = dedupKey
        return merged
    }
}

public struct TravelTransferEntryRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "travel_transfer_entries"

    public var id: String
    public var programId: String
    public var countryRegion: String
    public var city: String
    public var stationName: String
    public var stationCode: String?
    public var stationKind: TravelStationKind
    public var supportedAreasJSON: String
    public var excludedAreasJSON: String
    public var distanceLimitKm: Int?
    public var vehicleTypesJSON: String
    public var bookingLeadTime: String?
    public var surchargeNote: String?
    public var notes: String?
    public var dedupKey: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case programId = "program_id"
        case countryRegion = "country_region"
        case city
        case stationName = "station_name"
        case stationCode = "station_code"
        case stationKind = "station_kind"
        case supportedAreasJSON = "supported_areas_json"
        case excludedAreasJSON = "excluded_areas_json"
        case distanceLimitKm = "distance_limit_km"
        case vehicleTypesJSON = "vehicle_types_json"
        case bookingLeadTime = "booking_lead_time"
        case surchargeNote = "surcharge_note"
        case notes
        case dedupKey = "dedup_key"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        programId: String,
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
        notes: String? = nil,
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.programId = programId
        let trimmedCountry = countryRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.countryRegion = trimmedCountry.isEmpty ? "中国内地" : trimmedCountry
        let cleanCity = TravelLocationCatalog.normalizeCity(city, stationName: stationName)
        self.city = cleanCity
        self.stationName = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitCode = stationCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.stationCode = (explicitCode?.isEmpty == false)
            ? explicitCode
            : TravelLocationCatalog.inferStationCode(city: cleanCity, stationName: self.stationName)
        self.stationKind = stationKind ?? TravelLocationCatalog.inferStationKind(stationName: self.stationName)
        self.supportedAreasJSON = CoreJSON.encode(Self.dedupStrings(supportedAreas))
        self.excludedAreasJSON = CoreJSON.encode(Self.dedupStrings(excludedAreas))
        self.distanceLimitKm = distanceLimitKm.flatMap { $0 > 0 ? $0 : nil }
        self.vehicleTypesJSON = CoreJSON.encode(Self.dedupStrings(vehicleTypes))
        let trimmedLead = bookingLeadTime?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bookingLeadTime = (trimmedLead?.isEmpty == false) ? trimmedLead : nil
        let trimmedSurcharge = surchargeNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.surchargeNote = (trimmedSurcharge?.isEmpty == false) ? trimmedSurcharge : nil
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        self.dedupKey = Self.makeDedupKey(city: self.city, stationName: self.stationName)
        self.updatedAt = updatedAt
    }

    public var supportedAreas: [String] {
        get { CoreJSON.decode([String].self, from: supportedAreasJSON, default: []) }
        set { supportedAreasJSON = CoreJSON.encode(Self.dedupStrings(newValue)) }
    }

    public var excludedAreas: [String] {
        get { CoreJSON.decode([String].self, from: excludedAreasJSON, default: []) }
        set { excludedAreasJSON = CoreJSON.encode(Self.dedupStrings(newValue)) }
    }

    public var vehicleTypes: [String] {
        get { CoreJSON.decode([String].self, from: vehicleTypesJSON, default: []) }
        set { vehicleTypesJSON = CoreJSON.encode(Self.dedupStrings(newValue)) }
    }

    public static func makeDedupKey(city: String, stationName: String) -> String {
        [city, stationName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "|")
    }

    /// Merges non-empty incoming fields onto `self` without wiping existing details
    /// when an incremental snippet omits them.
    public func mergedIncremental(with incoming: TravelTransferEntryRecord, now: String) -> TravelTransferEntryRecord {
        let resolvedCountry = (incoming.countryRegion.isEmpty || incoming.countryRegion == "中国内地")
            ? countryRegion
            : incoming.countryRegion
        var merged = TravelTransferEntryRecord(
            id: id,
            programId: programId,
            countryRegion: resolvedCountry,
            city: incoming.city.isEmpty ? city : incoming.city,
            stationName: incoming.stationName.isEmpty ? stationName : incoming.stationName,
            stationCode: incoming.stationCode ?? stationCode,
            stationKind: incoming.stationKind,
            supportedAreas: incoming.supportedAreas.isEmpty ? supportedAreas : incoming.supportedAreas,
            excludedAreas: incoming.excludedAreas.isEmpty ? excludedAreas : incoming.excludedAreas,
            distanceLimitKm: incoming.distanceLimitKm ?? distanceLimitKm,
            vehicleTypes: incoming.vehicleTypes.isEmpty ? vehicleTypes : incoming.vehicleTypes,
            bookingLeadTime: incoming.bookingLeadTime ?? bookingLeadTime,
            surchargeNote: incoming.surchargeNote ?? surchargeNote,
            notes: incoming.notes ?? notes,
            updatedAt: now
        )
        merged.dedupKey = dedupKey
        return merged
    }

    private static func dedupStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in values {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }
}

// MARK: - Built-in Airport / Station Catalog & Location Matcher

public enum TravelLocationCatalog {
    public struct KnownAirport: Sendable {
        public let code: String
        public let city: String
        public let countryRegion: String
        public let aliases: [String]
    }

    public static let airports: [KnownAirport] = [
        // Mainland China major airports
        KnownAirport(code: "PVG", city: "上海", countryRegion: "中国内地", aliases: ["浦东", "上海浦东", "浦东国际机场", "浦东机场"]),
        KnownAirport(code: "SHA", city: "上海", countryRegion: "中国内地", aliases: ["虹桥国际机场", "虹桥机场", "上海虹桥机场"]),
        KnownAirport(code: "PEK", city: "北京", countryRegion: "中国内地", aliases: ["首都", "北京首都", "首都国际机场", "首都机场"]),
        KnownAirport(code: "PKX", city: "北京", countryRegion: "中国内地", aliases: ["大兴", "北京大兴", "大兴国际机场", "大兴机场"]),
        KnownAirport(code: "CAN", city: "广州", countryRegion: "中国内地", aliases: ["白云", "广州白云", "白云国际机场", "白云机场"]),
        KnownAirport(code: "SZX", city: "深圳", countryRegion: "中国内地", aliases: ["宝安", "深圳宝安", "宝安国际机场", "宝安机场"]),
        KnownAirport(code: "CTU", city: "成都", countryRegion: "中国内地", aliases: ["双流", "成都双流", "双流国际机场", "双流机场"]),
        KnownAirport(code: "TFU", city: "成都", countryRegion: "中国内地", aliases: ["天府", "成都天府", "天府国际机场", "天府机场"]),
        KnownAirport(code: "HGH", city: "杭州", countryRegion: "中国内地", aliases: ["萧山", "杭州萧山", "萧山国际机场", "萧山机场"]),
        KnownAirport(code: "NKG", city: "南京", countryRegion: "中国内地", aliases: ["禄口", "南京禄口", "禄口国际机场", "禄口机场"]),
        KnownAirport(code: "CKG", city: "重庆", countryRegion: "中国内地", aliases: ["江北", "重庆江北", "江北国际机场", "江北机场"]),
        KnownAirport(code: "XIY", city: "西安", countryRegion: "中国内地", aliases: ["咸阳", "西安咸阳", "咸阳国际机场", "咸阳机场"]),
        KnownAirport(code: "WUH", city: "武汉", countryRegion: "中国内地", aliases: ["天河", "武汉天河", "天河国际机场", "天河机场"]),
        KnownAirport(code: "CSX", city: "长沙", countryRegion: "中国内地", aliases: ["黄花", "长沙黄花", "黄花国际机场", "黄花机场"]),
        KnownAirport(code: "XMN", city: "厦门", countryRegion: "中国内地", aliases: ["高崎", "厦门高崎", "高崎国际机场", "高崎机场"]),
        KnownAirport(code: "KMG", city: "昆明", countryRegion: "中国内地", aliases: ["长水", "昆明长水", "长水国际机场", "长水机场"]),
        KnownAirport(code: "TAO", city: "青岛", countryRegion: "中国内地", aliases: ["胶东", "青岛胶东", "胶东国际机场", "胶东机场"]),
        KnownAirport(code: "DLC", city: "大连", countryRegion: "中国内地", aliases: ["周水子", "大连周水子", "周水子机场"]),
        KnownAirport(code: "SHE", city: "沈阳", countryRegion: "中国内地", aliases: ["桃仙", "沈阳桃仙", "桃仙国际机场"]),
        KnownAirport(code: "TSN", city: "天津", countryRegion: "中国内地", aliases: ["滨海", "天津滨海", "滨海国际机场"]),
        KnownAirport(code: "CGO", city: "郑州", countryRegion: "中国内地", aliases: ["新郑", "郑州新郑", "新郑国际机场"]),
        KnownAirport(code: "FOC", city: "福州", countryRegion: "中国内地", aliases: ["长乐", "福州长乐", "长乐国际机场"]),
        KnownAirport(code: "SYX", city: "三亚", countryRegion: "中国内地", aliases: ["凤凰", "三亚凤凰", "凤凰国际机场"]),
        KnownAirport(code: "HAK", city: "海口", countryRegion: "中国内地", aliases: ["美兰", "海口美兰", "美兰国际机场"]),
        KnownAirport(code: "HRB", city: "哈尔滨", countryRegion: "中国内地", aliases: ["太平", "哈尔滨太平", "太平国际机场"]),
        KnownAirport(code: "TNA", city: "济南", countryRegion: "中国内地", aliases: ["遥墙", "济南遥墙", "遥墙国际机场"]),
        KnownAirport(code: "NGB", city: "宁波", countryRegion: "中国内地", aliases: ["栎社", "宁波栎社", "栎社国际机场"]),
        KnownAirport(code: "WUX", city: "无锡", countryRegion: "中国内地", aliases: ["硕放", "苏南硕放", "无锡硕放"]),
        KnownAirport(code: "ZUH", city: "珠海", countryRegion: "中国内地", aliases: ["金湾", "珠海金湾", "金湾机场"]),
        KnownAirport(code: "URC", city: "乌鲁木齐", countryRegion: "中国内地", aliases: ["地窝堡", "天山国际机场", "乌鲁木齐机场"]),
        KnownAirport(code: "KWE", city: "贵阳", countryRegion: "中国内地", aliases: ["龙洞堡", "贵阳龙洞堡"]),
        KnownAirport(code: "NNG", city: "南宁", countryRegion: "中国内地", aliases: ["吴圩", "南宁吴圩"]),
        KnownAirport(code: "HFE", city: "合肥", countryRegion: "中国内地", aliases: ["新桥", "合肥新桥"]),
        KnownAirport(code: "KHN", city: "南昌", countryRegion: "中国内地", aliases: ["昌北", "南昌昌北"]),
        KnownAirport(code: "TYN", city: "太原", countryRegion: "中国内地", aliases: ["武宿", "太原武宿"]),
        KnownAirport(code: "CGQ", city: "长春", countryRegion: "中国内地", aliases: ["龙嘉", "长春龙嘉"]),
        KnownAirport(code: "LHW", city: "兰州", countryRegion: "中国内地", aliases: ["中川", "兰州中川"]),
        KnownAirport(code: "WNZ", city: "温州", countryRegion: "中国内地", aliases: ["龙湾", "温州龙湾"]),
        KnownAirport(code: "BAV", city: "包头", countryRegion: "中国内地", aliases: ["包头国际机场", "包头机场", "东河"]),
        KnownAirport(code: "NZH", city: "满洲里", countryRegion: "中国内地", aliases: ["满洲里西郊", "满洲里机场"]),
        KnownAirport(code: "HET", city: "呼和浩特", countryRegion: "中国内地", aliases: ["呼和浩特盛乐", "呼和浩特白塔", "白塔", "盛乐"]),
        KnownAirport(code: "CIF", city: "赤峰", countryRegion: "中国内地", aliases: ["赤峰玉龙", "玉龙机场"]),
        KnownAirport(code: "JHG", city: "西双版纳", countryRegion: "中国内地", aliases: ["西双版纳国际机场", "嘎洒"]),
        KnownAirport(code: "TCZ", city: "腾冲", countryRegion: "中国内地", aliases: ["腾冲驼峰", "驼峰机场"]),
        KnownAirport(code: "JJN", city: "泉州", countryRegion: "中国内地", aliases: ["泉州晋江", "晋江国际机场"]),
        KnownAirport(code: "KWL", city: "桂林", countryRegion: "中国内地", aliases: ["桂林两江", "两江国际机场"]),
        KnownAirport(code: "KOW", city: "赣州", countryRegion: "中国内地", aliases: ["赣州黄金", "黄金机场"]),
        KnownAirport(code: "YIH", city: "宜昌", countryRegion: "中国内地", aliases: ["宜昌三峡", "三峡国际机场"]),
        KnownAirport(code: "AKU", city: "阿克苏", countryRegion: "中国内地", aliases: ["红旗坡", "新疆红旗坡"]),
        KnownAirport(code: "YUS", city: "玉树", countryRegion: "中国内地", aliases: ["青海玉树", "玉树巴塘"]),
        KnownAirport(code: "XNN", city: "西宁", countryRegion: "中国内地", aliases: ["曹家堡", "青海曹家堡", "西宁曹家堡"]),
        KnownAirport(code: "LXA", city: "拉萨", countryRegion: "中国内地", aliases: ["拉萨贡嘎", "贡嘎国际机场"]),
        KnownAirport(code: "SJW", city: "石家庄", countryRegion: "中国内地", aliases: ["石家庄正定", "正定国际机场"]),
        KnownAirport(code: "SWA", city: "揭阳", countryRegion: "中国内地", aliases: ["揭阳潮汕", "潮汕机场"]),
        KnownAirport(code: "HUZ", city: "惠州", countryRegion: "中国内地", aliases: ["惠州平潭", "平潭机场"]),
        KnownAirport(code: "INC", city: "银川", countryRegion: "中国内地", aliases: ["银川河东", "河东国际机场"]),
        KnownAirport(code: "ZHA", city: "湛江", countryRegion: "中国内地", aliases: ["湛江吴川", "吴川国际机场"]),
        // HK / MO / TW & major international hubs
        KnownAirport(code: "HKG", city: "香港", countryRegion: "中国香港", aliases: ["赤鱲角", "香港国际机场", "香港机场"]),
        KnownAirport(code: "MFM", city: "澳门", countryRegion: "中国澳门", aliases: ["澳门国际机场", "澳门机场"]),
        KnownAirport(code: "TPE", city: "台北", countryRegion: "中国台湾", aliases: ["桃园", "台北桃园", "桃园国际机场"]),
        KnownAirport(code: "TSA", city: "台北", countryRegion: "中国台湾", aliases: ["松山", "台北松山"]),
        KnownAirport(code: "NRT", city: "东京", countryRegion: "日本", aliases: ["成田", "东京成田", "成田国际机场", "narita"]),
        KnownAirport(code: "HND", city: "东京", countryRegion: "日本", aliases: ["羽田", "东京羽田", "羽田机场", "haneda"]),
        KnownAirport(code: "KIX", city: "大阪", countryRegion: "日本", aliases: ["关西", "大阪关西", "关西国际机场", "kansai"]),
        KnownAirport(code: "SIN", city: "新加坡", countryRegion: "新加坡", aliases: ["樟宜", "新加坡樟宜", "changi"]),
        KnownAirport(code: "ICN", city: "首尔", countryRegion: "韩国", aliases: ["仁川", "首尔仁川", "incheon"]),
        KnownAirport(code: "GMP", city: "首尔", countryRegion: "韩国", aliases: ["金浦", "首尔金浦", "gimpo"]),
        KnownAirport(code: "BKK", city: "曼谷", countryRegion: "泰国", aliases: ["素万那普", "曼谷素万那普", "suvarnabhumi"]),
        KnownAirport(code: "DMK", city: "曼谷", countryRegion: "泰国", aliases: ["廊曼", "曼谷廊曼"]),
        KnownAirport(code: "KUL", city: "吉隆坡", countryRegion: "马来西亚", aliases: ["吉隆坡国际机场", "klia"]),
        KnownAirport(code: "DXB", city: "迪拜", countryRegion: "阿联酋", aliases: ["迪拜国际机场", "dubai"]),
        KnownAirport(code: "LHR", city: "伦敦", countryRegion: "英国", aliases: ["希思罗", "伦敦希思罗", "heathrow"]),
        KnownAirport(code: "CDG", city: "巴黎", countryRegion: "法国", aliases: ["戴高乐", "巴黎戴高乐"]),
        KnownAirport(code: "FRA", city: "法兰克福", countryRegion: "德国", aliases: ["法兰克福机场", "frankfurt"]),
        KnownAirport(code: "LAX", city: "洛杉矶", countryRegion: "美国", aliases: ["洛杉矶国际机场", "los angeles"]),
        KnownAirport(code: "JFK", city: "纽约", countryRegion: "美国", aliases: ["肯尼迪", "纽约肯尼迪"]),
        KnownAirport(code: "SFO", city: "旧金山", countryRegion: "美国", aliases: ["旧金山国际机场", "san francisco"]),
        KnownAirport(code: "SYD", city: "悉尼", countryRegion: "澳大利亚", aliases: ["悉尼国际机场", "sydney"]),
        KnownAirport(code: "MEL", city: "墨尔本", countryRegion: "澳大利亚", aliases: ["墨尔本机场", "melbourne"]),
    ]

    public static func inferStationKind(stationName: String) -> TravelStationKind {
        let lower = stationName.lowercased()
        let trainSignals = ["高铁", "火车站", "动车", "铁路", "虹桥站", "南站", "东站", "西站", "北站", "北京站", "上海站", "广州站", "深圳站", "杭州站", "南京站", "成都站", "武汉站", "郑州站", "西安站", "长沙站", "重庆站", "苏州站", "天津站"]
        if lower.contains("机场") || lower.contains("airport") || lower.contains("航站") {
            return .airport
        }
        if trainSignals.contains(where: { lower.contains($0) }) || (lower.hasSuffix("站") && !lower.contains("航站")) {
            return .trainStation
        }
        return .airport
    }

    public static func inferStationCode(city: String, stationName: String) -> String? {
        guard inferStationKind(stationName: stationName) == .airport else { return nil }
        let combined = "\(city) \(stationName)".lowercased()
        // Direct 3-letter uppercase IATA code in stationName (e.g. "上海浦东(PVG)")
        let pattern = #"\b([A-Z]{3})\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: stationName, range: NSRange(stationName.startIndex..., in: stationName)),
           let range = Range(match.range(at: 1), in: stationName) {
            let candidate = String(stationName[range])
            if airports.contains(where: { $0.code == candidate }) {
                return candidate
            }
        }
        for airport in airports {
            if airport.aliases.contains(where: { combined.contains($0.lowercased()) }) {
                return airport.code
            }
        }
        // Fallback: if city uniquely maps to a single airport in our catalog
        let cleanCity = normalizeCity(city, stationName: stationName)
        let cityMatches = airports.filter { $0.city == cleanCity }
        if cityMatches.count == 1 {
            return cityMatches[0].code
        }
        return nil
    }

    public static func normalizeCity(_ rawCity: String, stationName: String = "") -> String {
        var trimmed = rawCity.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("市"), trimmed.count >= 3 {
            trimmed = String(trimmed.dropLast())
        }
        if !trimmed.isEmpty {
            return trimmed
        }
        let lowerStation = stationName.lowercased()
        for airport in airports {
            if airport.aliases.contains(where: { lowerStation.contains($0.lowercased()) }) || lowerStation.contains(airport.city) {
                return airport.city
            }
        }
        return trimmed
    }

    public static func inferCountryRegion(city: String, stationName: String) -> String {
        let lower = "\(city) \(stationName)".lowercased()
        for airport in airports {
            if airport.city == city || airport.aliases.contains(where: { lower.contains($0.lowercased()) }) {
                return airport.countryRegion
            }
        }
        return "中国内地"
    }
}
