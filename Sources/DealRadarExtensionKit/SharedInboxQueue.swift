import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Lightweight task written by iOS Share Extension (staying well under the 30MB extension memory limit)
/// and consumed asynchronously by the main App or offloaded to Mac.
public struct SharedInboxTask: Identifiable, Codable, Hashable, Sendable {
    public enum Intent: String, Codable, Sendable {
        case importDeal = "import_deal"
        case updateCampaignProgress = "update_campaign_progress"
    }

    public var id: UUID
    public var createdAt: Date
    public var intent: Intent
    public var targetCampaignID: UUID?
    public var text: String
    public var sourceNote: String
    public var imageFilenames: [String]

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        intent: Intent = .importDeal,
        targetCampaignID: UUID? = nil,
        text: String = "",
        sourceNote: String = "系统分享",
        imageFilenames: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.intent = intent
        self.targetCampaignID = targetCampaignID
        self.text = text
        self.sourceNote = sourceNote
        self.imageFilenames = imageFilenames
    }
}

/// File-backed App Group inbox queue bridging Share Extension -> Main App cleanly on macOS & iOS
/// with zero CloudKit, GRDB, or AI framework dependencies.
public final class SharedInboxQueue: Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL) throws {
        self.directoryURL = directoryURL
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    public convenience init(appGroupIdentifier: String = DealRadarAppGroup.identifier) throws {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw NSError(domain: "DealRadar.Extension", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "App Group container unavailable: \(appGroupIdentifier)"
            ])
        }
        try self.init(directoryURL: container.appendingPathComponent("SharedInbox", isDirectory: true))
    }

    /// Enqueues a new share task, downscaling & compressing images into the shared inbox folder atomically.
    @discardableResult
    public func enqueue(
        intent: SharedInboxTask.Intent,
        targetCampaignID: UUID? = nil,
        text: String = "",
        sourceNote: String = "系统分享",
        imageDataList: [Data] = []
    ) throws -> SharedInboxTask {
        let taskID = UUID()
        var savedFilenames: [String] = []
        for (idx, rawData) in imageDataList.prefix(3).enumerated() {
            let compressed = Self.compressImageData(rawData) ?? rawData
            let filename = "\(taskID.uuidString)-\(idx).jpg"
            let imageURL = directoryURL.appendingPathComponent(filename)
            try compressed.write(to: imageURL, options: .atomic)
            savedFilenames.append(filename)
        }

        let task = SharedInboxTask(
            id: taskID,
            createdAt: Date(),
            intent: intent,
            targetCampaignID: targetCampaignID,
            text: text,
            sourceNote: sourceNote,
            imageFilenames: savedFilenames
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(task)
        let jsonURL = directoryURL.appendingPathComponent("\(taskID.uuidString).json")
        try data.write(to: jsonURL, options: .atomic)
        return task
    }

    /// Lists all pending tasks ordered oldest-first.
    public func pendingTasks() throws -> [SharedInboxTask] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var tasks: [SharedInboxTask] = []
        for url in urls where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let task = try? decoder.decode(SharedInboxTask.self, from: data) {
                tasks.append(task)
            }
        }
        return tasks.sorted { $0.createdAt < $1.createdAt }
    }

    /// Resolves local image URLs for a queued task.
    public func imageURLs(for task: SharedInboxTask) -> [URL] {
        task.imageFilenames
            .map { directoryURL.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Removes a completed task and its staged images from the shared inbox.
    public func markCompleted(_ task: SharedInboxTask) {
        let jsonURL = directoryURL.appendingPathComponent("\(task.id.uuidString).json")
        try? FileManager.default.removeItem(at: jsonURL)
        for filename in task.imageFilenames {
            let imgURL = directoryURL.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: imgURL)
        }
    }

    /// Downscales and JPEG-compresses raw image bytes via ImageIO so extension memory stays low.
    public static func compressImageData(
        _ data: Data,
        maxDimension: CGFloat = 1600,
        quality: CGFloat = 0.78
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
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, cgImage, destOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}
