import CloudKit
import CoreGraphics
import CryptoKit
import DealRadarCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Cross-platform codec converting `DealItem` <-> CloudKit `CKRecord` (`DealRecord`),
/// with content-addressed `CKAsset` compression and zero-reupload manifest diffing.
public enum DealRecordCodec {
    public static let zoneName = "DealRadarZone"
    public static let dealRecordType = "DealRecord"
    public static let currentRecordSchemaVersion: Int64 = 2

    public static var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    public static func recordID(for dealID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: dealID.uuidString, zoneID: zoneID)
    }

    public static func dealID(from recordID: CKRecord.ID) -> UUID? {
        UUID(uuidString: recordID.recordName)
    }

    /// Archives CloudKit system fields (`recordChangeTag`, creation/modification dates) into Data.
    public static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    /// Reconstructs a base `CKRecord` from archived system fields, or creates a fresh record if none exist.
    public static func makeBaseRecord(for dealID: UUID, systemFieldsData: Data?) -> CKRecord {
        if let data = systemFieldsData,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = true
            defer { unarchiver.finishDecoding() }
            if let restored = CKRecord(coder: unarchiver),
               restored.recordID == recordID(for: dealID) {
                return restored
            }
        }
        return CKRecord(recordType: dealRecordType, recordID: recordID(for: dealID))
    }

    /// Encodes a local `DealItem` into a `CKRecord` ready for `CKSyncEngine` upload.
    /// Local absolute image paths are stripped into content-addressed SHA-256 keys (`imageManifestJSON`),
    /// and `imageAssets` is only written when the manifest differs from `previousImageManifest` to avoid redundant asset uploads.
    public static func encode(
        deal: DealItem,
        existingSystemFields: Data?,
        previousImageManifest: Data? = nil,
        stagingDirectory: URL? = nil
    ) throws -> CKRecord {
        let record = makeBaseRecord(for: deal.id, systemFieldsData: existingSystemFields)
        let stagingDir = stagingDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-ck-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // Prepare content-addressed compressed image assets (up to 3 images).
        var assetKeys: [String] = []
        var preparedAssets: [CKAsset] = []
        for rawPath in deal.imageFilePaths.prefix(3) {
            let sourceURL = URL(fileURLWithPath: rawPath)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else { continue }
            if let prepared = prepareCompressedAsset(from: sourceURL, stagingDir: stagingDir) {
                assetKeys.append(prepared.key)
                preparedAssets.append(prepared.asset)
            }
        }

        // Strip machine-specific absolute paths from `payloadJSON` before uploading.
        var portableDeal = deal
        portableDeal.imageFilePaths = assetKeys
        portableDeal.actionEntries = deal.actionEntries.map { entry in
            var copy = entry
            if let imgPath = entry.imagePath,
               let idx = deal.imageFilePaths.firstIndex(of: imgPath),
               idx < assetKeys.count {
                copy.imagePath = assetKeys[idx]
            } else {
                copy.imagePath = nil
            }
            return copy
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payloadData = try encoder.encode(portableDeal)
        let manifestData = try encoder.encode(assetKeys)

        record["schemaVersion"] = currentRecordSchemaVersion as CKRecordValue
        record["updatedAt"] = deal.updatedAt as CKRecordValue
        record["hlcTimestamp"] = deal.hlcTimestamp as CKRecordValue?
        record["isDeleted"] = (deal.isDeleted ? 1 : 0) as CKRecordValue
        record["deletedAt"] = deal.deletedAt as CKRecordValue?
        record["mergedIntoID"] = deal.mergedIntoID?.uuidString as CKRecordValue?
        record["status"] = deal.status.rawValue as CKRecordValue
        record["offerKind"] = deal.offerKind.rawValue as CKRecordValue
        record["issuerName"] = deal.issuerName as CKRecordValue
        record["expireTime"] = deal.expireTime as CKRecordValue?
        // v2 stores full deal payload (containing raw SMS text, OCR text, and coupon codes) inside
        // CloudKit's end-to-end `encryptedValues` container instead of plaintext fields.
        record.encryptedValues["encryptedPayloadJSON"] = payloadData
        record["payloadJSON"] = nil

        let effectivePreviousManifest = previousImageManifest ?? (record["imageManifestJSON"] as? Data)
        if effectivePreviousManifest != manifestData {
            record["imageManifestJSON"] = manifestData as CKRecordValue
            record["imageAssets"] = preparedAssets.isEmpty ? nil : (preparedAssets as CKRecordValue)
        }

        return record
    }

    /// Decodes a `CKRecord` into a local `DealItem`, supporting both v2 `encryptedValues` and legacy v1 plaintext payloads,
    /// and immediately copying any downloaded `CKAsset` files out of CloudKit's ephemeral cache into `attachmentsDirectory`.
    public static func decode(
        record: CKRecord,
        attachmentsDirectory: URL
    ) throws -> DealItem {
        guard let payloadData = (record.encryptedValues["encryptedPayloadJSON"] as? Data)
            ?? (record["payloadJSON"] as? Data) else {
            throw NSError(domain: "DealRadar.Sync", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Missing encryptedPayloadJSON/payloadJSON in DealRecord \(record.recordID.recordName)"
            ])
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var deal = try decoder.decode(DealItem.self, from: payloadData)

        let manifestKeys: [String] = (record["imageManifestJSON"] as? Data)
            .flatMap { try? decoder.decode([String].self, from: $0) } ?? deal.imageFilePaths
        let ckAssets = record["imageAssets"] as? [CKAsset] ?? []

        try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)

        var keyToLocalPath: [String: String] = [:]
        var resolvedPaths: [String] = []
        for (idx, key) in manifestKeys.enumerated() {
            let safeName = URL(fileURLWithPath: key).lastPathComponent
            let destURL = attachmentsDirectory.appendingPathComponent(safeName)
            if !FileManager.default.fileExists(atPath: destURL.path),
               idx < ckAssets.count,
               let tempFileURL = ckAssets[idx].fileURL,
               FileManager.default.fileExists(atPath: tempFileURL.path) {
                try? FileManager.default.copyItem(at: tempFileURL, to: destURL)
            }
            if FileManager.default.fileExists(atPath: destURL.path) {
                keyToLocalPath[key] = destURL.path
                resolvedPaths.append(destURL.path)
            }
        }

        deal.imageFilePaths = resolvedPaths
        deal.actionEntries = deal.actionEntries.map { entry in
            var copy = entry
            if let key = entry.imagePath, let local = keyToLocalPath[key] {
                copy.imagePath = local
            } else if entry.imagePath != nil {
                copy.imagePath = nil
            }
            return copy
        }

        // Honor top-level scalar overrides if present.
        if let updatedAt = record["updatedAt"] as? Date {
            deal.updatedAt = max(deal.updatedAt, updatedAt)
        }
        if let hlc = record["hlcTimestamp"] as? String {
            deal.hlcTimestamp = hlc
        }
        if let deletedInt = record["isDeleted"] as? Int64 {
            deal.isDeleted = (deletedInt != 0)
        }
        if let deletedAt = record["deletedAt"] as? Date {
            deal.deletedAt = deletedAt
        }
        if let mergedIntoStr = record["mergedIntoID"] as? String, let mergedUUID = UUID(uuidString: mergedIntoStr) {
            deal.mergedIntoID = mergedUUID
        }

        return deal
    }

    // MARK: - Cross-Platform ImageIO Compression

    private static func prepareCompressedAsset(
        from sourceURL: URL,
        stagingDir: URL,
        maxDimension: CGFloat = 1600,
        jpegQuality: CGFloat = 0.78
    ) -> (key: String, asset: CKAsset)? {
        guard let rawData = try? Data(contentsOf: sourceURL), !rawData.isEmpty else { return nil }
        let compressedData = compressImageData(rawData, maxDimension: maxDimension, jpegQuality: jpegQuality) ?? rawData
        let ext = compressedData == rawData ? (sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension.lowercased()) : "jpg"

        let digest = SHA256.hash(data: compressedData)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let key = "asset-\(hex.prefix(24)).\(ext)"
        let stagedURL = stagingDir.appendingPathComponent(key)

        if !FileManager.default.fileExists(atPath: stagedURL.path) {
            do {
                try compressedData.write(to: stagedURL, options: .atomic)
            } catch {
                return nil
            }
        }
        return (key, CKAsset(fileURL: stagedURL))
    }

    /// Downscales and JPEG-compresses promotional screenshots via ImageIO (works identically on macOS & iOS).
    public static func compressImageData(
        _ data: Data,
        maxDimension: CGFloat = 1600,
        jpegQuality: CGFloat = 0.78
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let destOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ]
        CGImageDestinationAddImage(destination, cgImage, destOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}
