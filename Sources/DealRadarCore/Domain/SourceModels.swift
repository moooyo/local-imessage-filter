import CryptoKit
import Foundation
import GRDB

public struct SourceBlock: Codable, Hashable, Sendable {
    public let id: String       // "B1", "B2", ...
    public let author: String
    public let quoted: Bool
    public let text: String

    public init(id: String, author: String, quoted: Bool = false, text: String) {
        self.id = id
        self.author = author
        self.quoted = quoted
        self.text = text
    }
}

public struct VisionCodeRegion: Codable, Hashable, Sendable {
    public let id: String       // "QR1", "QR2", ...
    public let kind: String     // "qr"
    public let payload: String
    public let bbox: [Double]   // normalized [x, y, w, h]
    public let assetHash: String?

    public init(id: String, kind: String = "qr", payload: String, bbox: [Double], assetHash: String? = nil) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.bbox = bbox
        self.assetHash = assetHash
    }

    /// Merges `incoming` QR regions into `existing`, deduplicating identical detections per asset and
    /// allocating collision-free `QR#` identifiers within a source.
    public static func merging(
        _ existing: [VisionCodeRegion],
        with incoming: [VisionCodeRegion]
    ) -> [VisionCodeRegion] {
        var merged = existing
        var usedIDs = Set(existing.map(\.id))
        var nextIndex = (existing.compactMap { region -> Int? in
            guard region.id.hasPrefix("QR") else { return nil }
            return Int(region.id.dropFirst(2))
        }.max() ?? 0) + 1

        for code in incoming {
            let incomingHash = normalizedAssetKey(code.assetHash)
            let duplicate = merged.contains { current in
                current.kind == code.kind
                    && current.payload == code.payload
                    && current.bbox == code.bbox
                    && normalizedAssetKey(current.assetHash) == incomingHash
            }
            if duplicate { continue }

            let trimmedID = code.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalID: String
            if !trimmedID.isEmpty && !usedIDs.contains(trimmedID) {
                finalID = trimmedID
            } else {
                while usedIDs.contains("QR\(nextIndex)") { nextIndex += 1 }
                finalID = "QR\(nextIndex)"
                nextIndex += 1
            }
            usedIDs.insert(finalID)
            merged.append(
                VisionCodeRegion(
                    id: finalID,
                    kind: code.kind,
                    payload: code.payload,
                    bbox: code.bbox,
                    assetHash: code.assetHash
                )
            )
        }
        return merged
    }

    /// Returns whether this QR region unambiguously belongs to the poster identified by `(hash, filename)`.
    public func belongsToAsset(
        hash: String,
        filename: String,
        allowUnanchoredFallback: Bool
    ) -> Bool {
        if let key = Self.normalizedAssetKey(assetHash) {
            return key == hash.lowercased() || key == filename.lowercased()
        }
        return allowUnanchoredFallback
    }

    private static func normalizedAssetKey(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }
}

public struct PendingFactItem: Codable, Hashable, Sendable {
    public let id: String
    public internal(set) var fact: FactReadItem
    enum Selection: String, Codable, Sendable { case offer, period, holding, slot }
    /// A candidate is not a user choice. The selected values live on the owning receipt.
    var selections: Set<Selection> = []
    public enum Correction: String, Codable, Sendable { case inferredScope, explicitScope, credential }
    public internal(set) var correction: Correction?
    public var conflictsWithSelection: Bool { correction == .explicitScope }
    public internal(set) var candidateOfferIds: [String]
    public internal(set) var candidateEntitlementIds: [String]
    public let candidatePeriodKeys: [String]
    public let candidateHoldingIds: [String]
    public let candidateSlots: [String]
    public let createdAt: String

    public init(
        id: String,
        fact: FactReadItem,
        candidateOfferIds: [String] = [],
        candidateEntitlementIds: [String] = [],
        candidatePeriodKeys: [String] = [],
        candidateHoldingIds: [String] = [],
        candidateSlots: [String] = [],
        createdAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.fact = fact
        self.candidateOfferIds = candidateOfferIds
        self.candidateEntitlementIds = candidateEntitlementIds
        self.candidatePeriodKeys = candidatePeriodKeys
        self.candidateHoldingIds = candidateHoldingIds
        self.candidateSlots = candidateSlots
        self.createdAt = createdAt
    }
}

// MARK: - Consumed Message Log & Error-Case Tagging

public enum SourceErrorCategory: String, Codable, Hashable, CaseIterable, Sendable {
    case falseNegative = "false_negative"
    case falsePositive = "false_positive"
    case extractionError = "extraction_error"
    case mergeOrRoutingError = "merge_or_routing_error"
    case receiptOrProgressError = "receipt_or_progress_error"
    case other = "other"
}

public enum ConsumedSourceChannel: String, Codable, Hashable, CaseIterable, Sendable {
    case sms
    case wechat
    case manualImport = "manual_import"
}

public extension SourceKind {
    var consumedChannel: ConsumedSourceChannel {
        switch self {
        case .messages: return .sms
        case .wxGroup, .wxOfficial: return .wechat
        case .manual, .poster: return .manualImport
        }
    }
}

public enum SourceConsumptionOutcome: String, Codable, Hashable, CaseIterable, Sendable {
    case ingested
    case merged
    case filteredOut = "filtered_out"
    case failed
    case pending
}

public struct ConsumedSourceSummary: Equatable, Hashable, Sendable {
    public let source: SourceRecord
    public let channel: ConsumedSourceChannel
    public let outcome: SourceConsumptionOutcome
    public let linkedOfferIds: [String]
    public let linkedReceiptFactIds: [String]

    public init(
        source: SourceRecord,
        channel: ConsumedSourceChannel,
        outcome: SourceConsumptionOutcome,
        linkedOfferIds: [String] = [],
        linkedReceiptFactIds: [String] = []
    ) {
        self.source = source
        self.channel = channel
        self.outcome = outcome
        self.linkedOfferIds = linkedOfferIds
        self.linkedReceiptFactIds = linkedReceiptFactIds
    }
}

public struct SourceRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "sources"

    public var id: String
    public var kind: SourceKind
    public var streamKey: String
    public var upstreamId: String?
    public var senderId: String?
    public var revision: Int
    public internal(set) var discoveredRevision: Int = 0
    public var receivedAt: String
    public var sourceTimezone: String
    public var discoverStatus: LaneStatus
    public var factStatus: LaneStatus
    public var attachmentRetryAttempts: Int
    public var failureReason: String?
    public var rawText: String {
        didSet {
            if rawText != oldValue {
                repostFingerprint = Self.computeRepostFingerprint(rawText: rawText, assetHashesJSON: assetHashesJSON)
            }
        }
    }
    public var blocksJSON: String
    public var visionCodesJSON: String
    public var assetHashesJSON: String {
        didSet {
            if assetHashesJSON != oldValue {
                repostFingerprint = Self.computeRepostFingerprint(rawText: rawText, assetHashesJSON: assetHashesJSON)
            }
        }
    }
    /// Compact indexed SHA-256 fingerprint of normalized repost text + sorted asset hashes (nil when trivial).
    public internal(set) var repostFingerprint: String?
    /// Query projection only. The source row itself never persists receipt decisions.
    public internal(set) var pendingFacts: [PendingFactItem] = []
    public var errorFlag: Bool
    public var errorCategory: SourceErrorCategory?
    public var errorNote: String?
    public var flaggedAt: String?
    public var createdAt: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case streamKey = "stream_key"
        case upstreamId = "upstream_id"
        case senderId = "sender_id"
        case revision
        case discoveredRevision = "discovered_revision"
        case receivedAt = "received_at"
        case sourceTimezone = "source_timezone"
        case discoverStatus = "discover_status"
        case factStatus = "fact_status"
        case attachmentRetryAttempts = "attachment_retry_attempts"
        case failureReason = "failure_reason"
        case rawText = "raw_text"
        case blocksJSON = "blocks_json"
        case visionCodesJSON = "vision_codes_json"
        case assetHashesJSON = "asset_hashes_json"
        case repostFingerprint = "repost_fingerprint"
        case errorFlag = "error_flag"
        case errorCategory = "error_category"
        case errorNote = "error_note"
        case flaggedAt = "flagged_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        kind: SourceKind,
        streamKey: String,
        upstreamId: String? = nil,
        senderId: String? = nil,
        revision: Int = 1,
        receivedAt: String = ISO8601Timestamp.string(),
        sourceTimezone: String = "Asia/Shanghai",
        discoverStatus: LaneStatus = .pending,
        factStatus: LaneStatus = .pending,
        attachmentRetryAttempts: Int = 0,
        failureReason: String? = nil,
        rawText: String = "",
        blocks: [SourceBlock] = [],
        visionCodes: [VisionCodeRegion] = [],
        assetHashes: [String] = [],
        createdAt: String = ISO8601Timestamp.string(),
        updatedAt: String = ISO8601Timestamp.string(),
        errorFlag: Bool = false,
        errorCategory: SourceErrorCategory? = nil,
        errorNote: String? = nil,
        flaggedAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.streamKey = streamKey
        self.upstreamId = upstreamId
        self.senderId = senderId
        self.revision = revision
        self.receivedAt = receivedAt
        self.sourceTimezone = sourceTimezone
        self.discoverStatus = discoverStatus
        self.factStatus = factStatus
        self.attachmentRetryAttempts = attachmentRetryAttempts
        self.failureReason = failureReason
        self.rawText = rawText
        self.blocksJSON = CoreJSON.encode(blocks)
        self.visionCodesJSON = CoreJSON.encode(visionCodes)
        let encodedAssets = CoreJSON.encode(assetHashes)
        self.assetHashesJSON = encodedAssets
        self.repostFingerprint = Self.computeRepostFingerprint(rawText: rawText, assetHashes: assetHashes)
        self.errorFlag = errorFlag
        self.errorCategory = errorCategory
        self.errorNote = errorNote
        self.flaggedAt = flaggedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func normalizeTextForExactRepostMatch(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    public static func computeRepostFingerprint(rawText: String, assetHashesJSON: String) -> String? {
        let hashes = CoreJSON.decode([String].self, from: assetHashesJSON, default: [])
        return computeRepostFingerprint(rawText: rawText, assetHashes: hashes)
    }

    public static func computeRepostFingerprint(rawText: String, assetHashes: [String]) -> String? {
        let normText = normalizeTextForExactRepostMatch(rawText)
        let cleanedAssets = Array(
            Set(assetHashes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        ).sorted()
        if cleanedAssets.isEmpty && normText.count < 30 {
            return nil
        }
        var payload = Data()
        if !cleanedAssets.isEmpty {
            payload.append(contentsOf: cleanedAssets.joined(separator: ",").utf8)
        }
        payload.append(0)
        payload.append(contentsOf: normText.utf8)
        let digest = SHA256.hash(data: payload)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public var blocks: [SourceBlock] {
        get { CoreJSON.decode([SourceBlock].self, from: blocksJSON, default: []) }
        set { blocksJSON = CoreJSON.encode(newValue) }
    }

    /// Use the same host-assigned anchor for raw text in both inference and validation.
    public var evidenceBlocks: [SourceBlock] {
        let stored = blocks
        guard stored.isEmpty, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return stored }
        return [SourceBlock(id: "B1", author: senderId ?? "issuer", text: rawText)]
    }

    public var visionCodes: [VisionCodeRegion] {
        get { CoreJSON.decode([VisionCodeRegion].self, from: visionCodesJSON, default: []) }
        set { visionCodesJSON = CoreJSON.encode(newValue) }
    }

    public var assetHashes: [String] {
        get { CoreJSON.decode([String].self, from: assetHashesJSON, default: []) }
        set { assetHashesJSON = CoreJSON.encode(newValue) }
    }
}

public struct LocalKVRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "local_kv"

    public var key: String
    public var valueBlob: Data
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case key
        case valueBlob = "value_blob"
        case updatedAt = "updated_at"
    }

    public init(key: String, valueBlob: Data, updatedAt: String = ISO8601Timestamp.string()) {
        self.key = key
        self.valueBlob = valueBlob
        self.updatedAt = updatedAt
    }
}
