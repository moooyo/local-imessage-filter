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
    public let fact: FactReadItem
    public let candidateOfferIds: [String]
    public let candidateEntitlementIds: [String]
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

public struct SourceRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "sources"

    public var id: String
    public var kind: SourceKind
    public var streamKey: String
    public var upstreamId: String?
    public var senderId: String?
    public var revision: Int
    public var receivedAt: String
    public var sourceTimezone: String
    public var discoverStatus: LaneStatus
    public var factStatus: LaneStatus
    public var attachmentRetryAttempts: Int
    public var failureReason: String?
    public var rawText: String
    public var blocksJSON: String
    public var visionCodesJSON: String
    public var assetHashesJSON: String
    public var pendingFactsJSON: String
    public var dismissedFactIdsJSON: String
    public var appliedFactIdsJSON: String
    public var createdAt: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case streamKey = "stream_key"
        case upstreamId = "upstream_id"
        case senderId = "sender_id"
        case revision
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
        case pendingFactsJSON = "pending_facts_json"
        case dismissedFactIdsJSON = "dismissed_fact_ids_json"
        case appliedFactIdsJSON = "applied_fact_ids_json"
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
        pendingFacts: [PendingFactItem] = [],
        dismissedFactIds: [String] = [],
        createdAt: String = ISO8601Timestamp.string(),
        updatedAt: String = ISO8601Timestamp.string()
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
        self.assetHashesJSON = CoreJSON.encode(assetHashes)
        self.pendingFactsJSON = CoreJSON.encode(pendingFacts)
        self.dismissedFactIdsJSON = CoreJSON.encode(dismissedFactIds)
        self.appliedFactIdsJSON = "[]"
        self.createdAt = createdAt
        self.updatedAt = updatedAt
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

    var appliedFactIds: Set<String> {
        get { Set(CoreJSON.decode([String].self, from: appliedFactIdsJSON, default: [])) }
        set { appliedFactIdsJSON = CoreJSON.encode(newValue.sorted()) }
    }

    public var visionCodes: [VisionCodeRegion] {
        get { CoreJSON.decode([VisionCodeRegion].self, from: visionCodesJSON, default: []) }
        set { visionCodesJSON = CoreJSON.encode(newValue) }
    }

    public var assetHashes: [String] {
        get { CoreJSON.decode([String].self, from: assetHashesJSON, default: []) }
        set { assetHashesJSON = CoreJSON.encode(newValue) }
    }

    public var pendingFacts: [PendingFactItem] {
        get { CoreJSON.decode([PendingFactItem].self, from: pendingFactsJSON, default: []) }
        set { pendingFactsJSON = CoreJSON.encode(newValue) }
    }

    public var dismissedFactIds: [String] {
        get { CoreJSON.decode([String].self, from: dismissedFactIdsJSON, default: []) }
        set { dismissedFactIdsJSON = CoreJSON.encode(newValue) }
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
