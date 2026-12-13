import Foundation

/// Top-left normalized bounding box in `[0, 1] x [0, 1]` coordinates (`y = 0` at top of image, `y = 1` at bottom).
/// Pure-Swift value type requiring zero Vision or CoreGraphics imports.
public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    /// Converts a Vision bottom-left normalized rect (`origin.y = 0` at bottom) into top-left coordinates.
    public static func fromVisionBottomLeft(x: Double, y: Double, width: Double, height: Double) -> NormalizedRect {
        NormalizedRect(x: x, y: max(0, 1.0 - y - height), width: width, height: height)
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func union(_ other: NormalizedRect) -> NormalizedRect {
        let nx = min(minX, other.minX)
        let ny = min(minY, other.minY)
        let mx = max(maxX, other.maxX)
        let my = max(maxY, other.maxY)
        return NormalizedRect(x: nx, y: ny, width: mx - nx, height: my - ny)
    }

    public func contains(x px: Double, y py: Double, padding: Double = 0) -> Bool {
        px >= (minX - padding) && px <= (maxX + padding) && py >= (minY - padding) && py <= (maxY + padding)
    }

    /// Shortest Euclidean distance from point `(px, py)` to this rectangle (`0` if inside).
    public func distanceToPoint(x px: Double, y py: Double) -> Double {
        let dx = max(minX - px, 0, px - maxX)
        let dy = max(minY - py, 0, py - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// Single OCR text observation anchored to its top-left normalized bounding box.
public struct SpatialTextBox: Codable, Equatable, Hashable, Sendable {
    public let text: String
    public let box: NormalizedRect
    public let confidence: Float

    public init(text: String, box: NormalizedRect, confidence: Float = 1.0) {
        self.text = text
        self.box = box
        self.confidence = confidence
    }
}

/// Decoded QR code anchored to its spatial location and source image path.
public struct SpatialQRCode: Codable, Equatable, Hashable, Sendable {
    public let payload: String
    public let box: NormalizedRect
    public let imagePath: String

    public init(payload: String, box: NormalizedRect, imagePath: String) {
        self.payload = payload
        self.box = box
        self.imagePath = imagePath
    }

    public var asDetectedQRCode: DetectedQRCode {
        DetectedQRCode(payload: payload, imagePath: imagePath)
    }
}

/// A spatially clustered card/column region inside a poster or multi-card chat screenshot,
/// with restored row/table lines and geometrically bound QR codes.
public struct PosterLayoutRegion: Codable, Equatable, Hashable, Sendable {
    public let index: Int
    public let boundingBox: NormalizedRect
    public let lines: [String]
    public let formattedText: String
    public let boundQRCodes: [SpatialQRCode]
    public let detectedIssuer: String?

    public init(
        index: Int,
        boundingBox: NormalizedRect,
        lines: [String],
        formattedText: String,
        boundQRCodes: [SpatialQRCode] = [],
        detectedIssuer: String? = nil
    ) {
        self.index = index
        self.boundingBox = boundingBox
        self.lines = lines
        self.formattedText = formattedText
        self.boundQRCodes = boundQRCodes
        self.detectedIssuer = detectedIssuer
    }
}

/// Result of single-pass Vision perception + deterministic spatial layout clustering on one image.
public struct AnalyzedPosterImage: Codable, Equatable, Hashable, Sendable {
    public let imagePath: String
    public let rawTextBoxes: [SpatialTextBox]
    public let qrCodes: [SpatialQRCode]
    public let regions: [PosterLayoutRegion]
    public let renderedText: String
    public let droppedNoiseBoxCount: Int

    public init(
        imagePath: String,
        rawTextBoxes: [SpatialTextBox],
        qrCodes: [SpatialQRCode],
        regions: [PosterLayoutRegion],
        renderedText: String,
        droppedNoiseBoxCount: Int = 0
    ) {
        self.imagePath = imagePath
        self.rawTextBoxes = rawTextBoxes
        self.qrCodes = qrCodes
        self.regions = regions
        self.renderedText = renderedText
        self.droppedNoiseBoxCount = droppedNoiseBoxCount
    }

    public var detectedQRCodes: [DetectedQRCode] {
        qrCodes.map(\.asDetectedQRCode)
    }
}

/// Typed content block inside a `NormalizedMessageDocument`, preserving native channel structure
/// (WeChat multi-article pushes, forwarded link cards, quoted group replies, SMS text) instead of
/// flattening everything into an unstructured string.
public enum DocumentBlock: Codable, Equatable, Hashable, Sendable {
    case smsText(body: String)
    case wechatArticle(title: String, summary: String, url: String?, sourceApp: String?)
    case wechatLinkCard(title: String, summary: String, url: String?, sourceApp: String?)
    case wechatGroupQuote(quoted: String, reply: String)
    case plainText(body: String)

    /// True when this block represents a self-contained structured card/article eligible for
    /// zero-LLM deterministic multi-offer splitting.
    public var isStructuredCard: Bool {
        switch self {
        case .wechatArticle, .wechatLinkCard:
            return true
        case .smsText, .wechatGroupQuote, .plainText:
            return false
        }
    }

    public var renderedText: String {
        switch self {
        case .smsText(let body), .plainText(let body):
            return body.trimmingCharacters(in: .whitespacesAndNewlines)
        case .wechatArticle(let title, let summary, let url, let sourceApp),
             .wechatLinkCard(let title, let summary, let url, let sourceApp):
            var parts: [String] = []
            if let sourceApp, !sourceApp.isEmpty {
                parts.append("来源：\(sourceApp)")
            }
            if !title.isEmpty {
                parts.append("标题：\(title)")
            }
            if !summary.isEmpty && summary != title {
                parts.append("摘要：\(summary)")
            }
            if let url, !url.isEmpty {
                parts.append("链接：\(url)")
            }
            return parts.joined(separator: "\n")
        case .wechatGroupQuote(let quoted, let reply):
            var parts: [String] = []
            if !reply.isEmpty { parts.append(reply) }
            if !quoted.isEmpty { parts.append("引用内容：\(quoted)") }
            return parts.joined(separator: "\n")
        }
    }
}

/// A deterministic zero-LLM offer segment produced from structured document blocks or independent
/// spatial poster card regions, preserving exact 1-to-1 QR/image bindings.
public struct DeterministicOfferSegment: Equatable, Sendable {
    public let text: String
    public let boundQRCodes: [DetectedQRCode]
    public let sourceImagePaths: [String]
    public let origin: Origin

    public enum Origin: String, Sendable {
        case structuredCard
        case spatialPosterRegion
        case multiIssuerList
    }

    public init(
        text: String,
        boundQRCodes: [DetectedQRCode] = [],
        sourceImagePaths: [String] = [],
        origin: Origin
    ) {
        self.text = text
        self.boundQRCodes = boundQRCodes
        self.sourceImagePaths = sourceImagePaths
        self.origin = origin
    }
}

/// Native multimodal intermediate representation uniting typed message blocks and spatially
/// analyzed poster images before grounding, splitting, and LLM inference.
public struct NormalizedMessageDocument: Codable, Equatable, Sendable {
    public var channelHeader: String
    public var sender: String
    public var receivedAt: Date
    public var sourceKind: SourceKind
    public var channelProfile: ChannelProfile
    public var sourceMessageID: String?
    public var blocks: [DocumentBlock]
    public var analyzedImages: [AnalyzedPosterImage]

    public init(
        channelHeader: String = "",
        sender: String,
        receivedAt: Date = Date(),
        sourceKind: SourceKind = .messages,
        channelProfile: ChannelProfile? = nil,
        sourceMessageID: String? = nil,
        blocks: [DocumentBlock] = [],
        analyzedImages: [AnalyzedPosterImage] = []
    ) {
        self.channelHeader = channelHeader
        self.sender = sender
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.channelProfile = channelProfile ?? ChannelProfile.infer(
            sourceKind: sourceKind,
            sourceMessageID: sourceMessageID,
            text: channelHeader
        )
        self.sourceMessageID = sourceMessageID
        self.blocks = blocks
        self.analyzedImages = analyzedImages
    }

    public var renderedTextBlocks: String {
        var parts: [String] = []
        let header = channelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !header.isEmpty {
            parts.append(header)
        }
        for block in blocks {
            let rendered = block.renderedText
            if !rendered.isEmpty {
                parts.append(rendered)
            }
        }
        return parts.joined(separator: "\n")
    }

    public var combinedOCRText: String {
        analyzedImages
            .map { $0.renderedText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n---\n")
    }

    public var allDetectedQRCodes: [DetectedQRCode] {
        var seen = Set<String>()
        var result: [DetectedQRCode] = []
        for img in analyzedImages {
            for qr in img.qrCodes where !qr.payload.isEmpty && seen.insert(qr.payload).inserted {
                result.append(qr.asDetectedQRCode)
            }
        }
        return result
    }

    public var structuredCardCount: Int {
        blocks.filter(\.isStructuredCard).count
    }
}
