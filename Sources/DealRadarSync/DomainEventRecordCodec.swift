import CloudKit
import DealRadarCore
import DealRadarDomain
import Foundation

/// Cross-platform CloudKit codec for immutable append-only `DomainEventRecord`s (`DomainEventRecord`).
///
/// Key Stage-3 properties:
/// - **Zero `serverRecordChanged` conflicts:** Every `DomainEventRecord` is immutable and keyed by
///   `ev-<eventID.uuidString>`, so concurrent offline edits on Mac and iPhone never collide on the
///   same CloudKit record.
/// - **End-to-end encrypted payload:** Event `payloadJSON` lives inside CloudKit's
///   `record.encryptedValues["encryptedPayloadJSON"]` container (never plaintext fields).
/// - **Zero-reupload attachments:** Content-addressed `AttachmentStore` JPEGs (`<64-hex>.jpg`) are
///   attached directly via `CKAsset(fileURL:)` only on the event that introduces them.
public enum DomainEventRecordCodec {
    public static let recordType = "DomainEventRecord"
    public static let recordNamePrefix = "ev-"
    public static let currentRecordSchemaVersion: Int64 = 1

    public static func recordID(for eventID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(recordNamePrefix)\(eventID.uuidString)", zoneID: DealRecordCodec.zoneID)
    }

    public static func eventID(from recordID: CKRecord.ID) -> UUID? {
        guard recordID.recordName.hasPrefix(recordNamePrefix) else { return nil }
        return UUID(uuidString: String(recordID.recordName.dropFirst(recordNamePrefix.count)))
    }

    public static func encode(
        event: DomainEventRecord,
        attachmentStore: AttachmentStore
    ) throws -> CKRecord {
        let record = CKRecord(recordType: recordType, recordID: recordID(for: event.id))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        record["recordSchemaVersion"] = currentRecordSchemaVersion as CKRecordValue
        record["aggregateType"] = event.aggregateType.rawValue as CKRecordValue
        record["aggregateID"] = event.aggregateID.uuidString as CKRecordValue
        record["hlc"] = event.hlc as CKRecordValue
        record["authority"] = event.authority.rawValue as CKRecordValue
        record["eventSchemaVersion"] = Int64(event.schemaVersion) as CKRecordValue
        record["eventType"] = event.eventType as CKRecordValue
        record["createdAt"] = event.createdAt as CKRecordValue
        record["attachmentSHAsJSON"] = (try encoder.encode(event.attachmentSHAs)) as CKRecordValue
        record.encryptedValues["encryptedPayloadJSON"] = event.payloadJSON

        var assets: [CKAsset] = []
        for sha in event.attachmentSHAs {
            let fileURL = attachmentStore.fileURL(for: sha)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                assets.append(CKAsset(fileURL: fileURL))
            }
        }
        if !assets.isEmpty {
            record["attachmentAssets"] = assets as CKRecordValue
        }
        return record
    }

    public static func decode(
        record: CKRecord,
        attachmentStore: AttachmentStore
    ) async throws -> DomainEventRecord {
        guard let eventID = eventID(from: record.recordID),
              let aggTypeRaw = record["aggregateType"] as? String,
              let aggType = DomainAggregateType(rawValue: aggTypeRaw),
              let aggIDRaw = record["aggregateID"] as? String,
              let aggID = UUID(uuidString: aggIDRaw),
              let hlc = record["hlc"] as? String,
              let authRaw = record["authority"] as? String,
              let authority = DomainEventAuthority(rawValue: authRaw),
              let eventType = record["eventType"] as? String,
              let payloadData = record.encryptedValues["encryptedPayloadJSON"] as? Data else {
            throw NSError(
                domain: "DealRadar.DomainEventRecordCodec",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Malformed or unencrypted DomainEventRecord"]
            )
        }

        let schemaVersion = Int((record["eventSchemaVersion"] as? Int64) ?? 1)
        let createdAt = (record["createdAt"] as? Date) ?? Date()
        let attachmentSHAs: [String] = {
            if let data = record["attachmentSHAsJSON"] as? Data,
               let decoded = try? JSONDecoder().decode([String].self, from: data) {
                return decoded
            }
            return []
        }()

        // Copy downloaded CKAsset files out of CloudKit's ephemeral cache into content-addressed
        // AttachmentStore WITHOUT re-encoding so SHA-256 keys stay identical across devices.
        if let assets = record["attachmentAssets"] as? [CKAsset] {
            for (idx, asset) in assets.enumerated() {
                guard let tempURL = asset.fileURL else { continue }
                let expectedSHA = idx < attachmentSHAs.count ? attachmentSHAs[idx] : nil
                _ = try? await attachmentStore.ingestNormalizedFile(
                    at: tempURL,
                    expectedSHA256: expectedSHA
                )
            }
        }

        return DomainEventRecord(
            id: eventID,
            aggregateType: aggType,
            aggregateID: aggID,
            hlc: hlc,
            authority: authority,
            schemaVersion: schemaVersion,
            eventType: eventType,
            payloadJSON: payloadData,
            attachmentSHAs: attachmentSHAs,
            createdAt: createdAt
        )
    }
}
