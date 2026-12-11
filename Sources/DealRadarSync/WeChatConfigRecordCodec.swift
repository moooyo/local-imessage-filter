import CloudKit
import DealRadarCore
import Foundation

/// End-to-end encrypted CloudKit codec for the singleton `WeChatSyncConfig` record
/// (DB decryption key, image V2/XOR keys, account ID, and monitored WeChat groups/subscriptions).
/// All sensitive credentials and group names are stored exclusively inside `record.encryptedValues["encryptedWeChatConfigJSON"]`.
public enum WeChatConfigRecordCodec {
    public static let recordType = "WeChatConfigRecord"
    public static let singletonRecordName = "wechat-config-singleton"
    public static let currentRecordSchemaVersion: Int64 = 1

    public static var singletonRecordID: CKRecord.ID {
        CKRecord.ID(recordName: singletonRecordName, zoneID: DealRecordCodec.zoneID)
    }

    public static func isWeChatConfigRecordID(_ recordID: CKRecord.ID) -> Bool {
        recordID.recordName == singletonRecordName
    }

    public static func encodeSystemFields(of record: CKRecord) -> Data {
        DealRecordCodec.encodeSystemFields(of: record)
    }

    public static func makeBaseRecord(systemFieldsData: Data?) -> CKRecord {
        if let data = systemFieldsData,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = true
            defer { unarchiver.finishDecoding() }
            if let restored = CKRecord(coder: unarchiver),
               restored.recordID == singletonRecordID {
                return restored
            }
        }
        return CKRecord(recordType: recordType, recordID: singletonRecordID)
    }

    public static func encode(
        config: WeChatSyncConfig,
        existingSystemFields: Data?
    ) throws -> CKRecord {
        let record = makeBaseRecord(systemFieldsData: existingSystemFields)
        // Strip machine-local custom directory path before uploading to CloudKit.
        var portable = config
        portable.customDataDirectoryPath = ""

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payloadData = try encoder.encode(portable)

        record["schemaVersion"] = currentRecordSchemaVersion as CKRecordValue
        record["updatedAt"] = config.updatedAt as CKRecordValue
        record["hlcTimestamp"] = config.hlcTimestamp as CKRecordValue?
        record.encryptedValues["encryptedWeChatConfigJSON"] = payloadData
        return record
    }

    public static func decode(record: CKRecord) throws -> WeChatSyncConfig {
        guard let payloadData = record.encryptedValues["encryptedWeChatConfigJSON"] as? Data else {
            throw NSError(domain: "DealRadar.Sync", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Missing encryptedWeChatConfigJSON in WeChatConfigRecord"
            ])
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var config = try decoder.decode(WeChatSyncConfig.self, from: payloadData)
        config.customDataDirectoryPath = ""
        if let updatedAt = record["updatedAt"] as? Date {
            config.updatedAt = max(config.updatedAt, updatedAt)
        }
        if let hlc = record["hlcTimestamp"] as? String {
            config.hlcTimestamp = hlc
        }
        return config
    }
}
