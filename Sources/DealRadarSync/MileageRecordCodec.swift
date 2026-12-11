import CloudKit
import DealRadarCore
import Foundation

/// Cross-platform encrypted CloudKit codec converting `MileageAccount` <-> `CKRecord` (`MileageAccountRecord`)
/// inside the existing `DealRadarZone` private zone.
/// All sensitive member balances, expiry batches, and masked card numbers are encrypted inside
/// `record.encryptedValues["encryptedMileageJSON"]`, and machine-local `sessionStatus` is stripped before upload.
public enum MileageRecordCodec {
    public static let recordType = "MileageAccountRecord"
    public static let recordNamePrefix = "mileage-"
    public static let currentRecordSchemaVersion: Int64 = 1

    public static func recordID(for accountID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(recordNamePrefix)\(accountID.uuidString)", zoneID: DealRecordCodec.zoneID)
    }

    public static func accountID(from recordID: CKRecord.ID) -> UUID? {
        guard recordID.recordName.hasPrefix(recordNamePrefix) else { return nil }
        return UUID(uuidString: String(recordID.recordName.dropFirst(recordNamePrefix.count)))
    }

    public static func encodeSystemFields(of record: CKRecord) -> Data {
        DealRecordCodec.encodeSystemFields(of: record)
    }

    public static func makeBaseRecord(for accountID: UUID, systemFieldsData: Data?) -> CKRecord {
        if let data = systemFieldsData,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = true
            defer { unarchiver.finishDecoding() }
            if let restored = CKRecord(coder: unarchiver),
               restored.recordID == recordID(for: accountID) {
                return restored
            }
        }
        return CKRecord(recordType: recordType, recordID: recordID(for: accountID))
    }

    public static func encode(
        account: MileageAccount,
        existingSystemFields: Data?
    ) throws -> CKRecord {
        let record = makeBaseRecord(for: account.id, systemFieldsData: existingSystemFields)
        // Strip machine-local WebKit session status before uploading to CloudKit.
        var portable = account
        portable.sessionStatus = .unlinked

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payloadData = try encoder.encode(portable)

        record["schemaVersion"] = currentRecordSchemaVersion as CKRecordValue
        record["issuerName"] = account.issuerName as CKRecordValue
        record["updatedAt"] = account.updatedAt as CKRecordValue
        record["hlcTimestamp"] = account.hlcTimestamp as CKRecordValue?
        record["isDeleted"] = (account.isDeleted ? 1 : 0) as CKRecordValue
        record.encryptedValues["encryptedMileageJSON"] = payloadData
        return record
    }

    public static func decode(record: CKRecord) throws -> MileageAccount {
        guard let payloadData = record.encryptedValues["encryptedMileageJSON"] as? Data else {
            throw NSError(domain: "DealRadar.Sync", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Missing encryptedMileageJSON in MileageAccountRecord \(record.recordID.recordName)"
            ])
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var account = try decoder.decode(MileageAccount.self, from: payloadData)
        account.sessionStatus = .unlinked
        if let updatedAt = record["updatedAt"] as? Date {
            account.updatedAt = max(account.updatedAt, updatedAt)
        }
        if let hlc = record["hlcTimestamp"] as? String {
            account.hlcTimestamp = hlc
        }
        if let deletedInt = record["isDeleted"] as? Int64 {
            account.isDeleted = (deletedInt != 0)
        }
        return account
    }
}
