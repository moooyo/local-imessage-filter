import CloudKit
import CryptoKit
import DealRadarCore
import Foundation

/// CloudKit task uploaded by iPhone (when Apple Intelligence is unavailable or offload mode is enabled)
/// and processed asynchronously by Mac, which then pushes the structured `DealRecord` back to iPhone.
public struct RemoteInboxTask: Identifiable, Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case pending
        case done
    }

    public var id: UUID
    public var createdAt: Date
    public var intent: SharedInboxTask.Intent
    public var targetCampaignID: UUID?
    public var rawText: String
    public var sourceNote: String
    public var imageFilePaths: [String]
    public var state: State

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        intent: SharedInboxTask.Intent = .importDeal,
        targetCampaignID: UUID? = nil,
        rawText: String = "",
        sourceNote: String = "iPhone 卸载识别",
        imageFilePaths: [String] = [],
        state: State = .pending
    ) {
        self.id = id
        self.createdAt = createdAt
        self.intent = intent
        self.targetCampaignID = targetCampaignID
        self.rawText = rawText
        self.sourceNote = sourceNote
        self.imageFilePaths = imageFilePaths
        self.state = state
    }
}

/// Cross-platform codec converting `RemoteInboxTask` <-> CloudKit `CKRecord` inside `DealRadarZone`.
public enum RemoteInboxCodec {
    public static let recordType = "RemoteInboxTask"
    public static let recordNamePrefix = "inbox-"

    public static func recordID(for taskID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(recordNamePrefix)\(taskID.uuidString)", zoneID: DealRecordCodec.zoneID)
    }

    public static func taskID(from recordID: CKRecord.ID) -> UUID? {
        guard recordID.recordName.hasPrefix(recordNamePrefix) else { return nil }
        return UUID(uuidString: String(recordID.recordName.dropFirst(recordNamePrefix.count)))
    }

    public static func encode(
        task: RemoteInboxTask,
        stagingDirectory: URL? = nil
    ) throws -> CKRecord {
        let record = CKRecord(recordType: recordType, recordID: recordID(for: task.id))
        let stagingDir = stagingDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-ck-inbox-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var assetKeys: [String] = []
        var assets: [CKAsset] = []
        for (idx, rawPath) in task.imageFilePaths.prefix(3).enumerated() {
            let url = URL(fileURLWithPath: rawPath)
            guard let rawData = try? Data(contentsOf: url), !rawData.isEmpty else { continue }
            let compressed = DealRecordCodec.compressImageData(rawData) ?? rawData
            let key = "inbox-\(task.id.uuidString)-\(idx).jpg"
            let stagedURL = stagingDir.appendingPathComponent(key)
            try compressed.write(to: stagedURL, options: .atomic)
            assetKeys.append(key)
            assets.append(CKAsset(fileURL: stagedURL))
        }

        record["createdAt"] = task.createdAt as CKRecordValue
        record["intent"] = task.intent.rawValue as CKRecordValue
        record["targetCampaignID"] = task.targetCampaignID?.uuidString as CKRecordValue?
        record["rawText"] = task.rawText as CKRecordValue
        record["sourceNote"] = task.sourceNote as CKRecordValue
        record["state"] = task.state.rawValue as CKRecordValue
        record["imageKeys"] = assetKeys as CKRecordValue
        if !assets.isEmpty {
            record["imageAssets"] = assets as CKRecordValue
        }
        return record
    }

    public static func decode(
        record: CKRecord,
        attachmentsDirectory: URL
    ) throws -> RemoteInboxTask {
        guard let taskID = taskID(from: record.recordID) else {
            throw NSError(domain: "DealRadar.Sync", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Invalid RemoteInboxTask recordName: \(record.recordID.recordName)"
            ])
        }

        let createdAt = (record["createdAt"] as? Date) ?? Date()
        let intentRaw = (record["intent"] as? String) ?? SharedInboxTask.Intent.importDeal.rawValue
        let intent = SharedInboxTask.Intent(rawValue: intentRaw) ?? .importDeal
        let targetCampaignID = (record["targetCampaignID"] as? String).flatMap(UUID.init)
        let rawText = (record["rawText"] as? String) ?? ""
        let sourceNote = (record["sourceNote"] as? String) ?? "iPhone 卸载识别"
        let stateRaw = (record["state"] as? String) ?? RemoteInboxTask.State.pending.rawValue
        let state = RemoteInboxTask.State(rawValue: stateRaw) ?? .pending

        let keys = (record["imageKeys"] as? [String]) ?? []
        let assets = (record["imageAssets"] as? [CKAsset]) ?? []
        try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)

        var resolvedPaths: [String] = []
        for (idx, asset) in assets.enumerated() {
            guard let tempURL = asset.fileURL, FileManager.default.fileExists(atPath: tempURL.path) else { continue }
            let name = idx < keys.count ? URL(fileURLWithPath: keys[idx]).lastPathComponent : "inbox-\(taskID.uuidString)-\(idx).jpg"
            let destURL = attachmentsDirectory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.copyItem(at: tempURL, to: destURL)
            }
            if FileManager.default.fileExists(atPath: destURL.path) {
                resolvedPaths.append(destURL.path)
            }
        }

        return RemoteInboxTask(
            id: taskID,
            createdAt: createdAt,
            intent: intent,
            targetCampaignID: targetCampaignID,
            rawText: rawText,
            sourceNote: sourceNote,
            imageFilePaths: resolvedPaths,
            state: state
        )
    }
}
