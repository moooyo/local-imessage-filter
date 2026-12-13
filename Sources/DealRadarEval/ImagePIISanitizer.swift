import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Options controlling character-level Vision PII redaction on evaluation images.
public struct ImageSanitizeOptions: Sendable {
    public var redactURLs: Bool
    public var redactAllQRCodes: Bool
    public var paddingPixels: CGFloat

    public init(
        redactURLs: Bool = true,
        redactAllQRCodes: Bool = false,
        paddingPixels: CGFloat = 4.0
    ) {
        self.redactURLs = redactURLs
        self.redactAllQRCodes = redactAllQRCodes
        self.paddingPixels = paddingPixels
    }
}

/// Summary of a single redacted region or detected QR code inside an image.
public struct ImageRedactionItem: Equatable, Sendable {
    public let kind: String
    public let label: String
    public let pixelRect: CGRect

    public init(kind: String, label: String, pixelRect: CGRect) {
        self.kind = kind
        self.label = label
        self.pixelRect = pixelRect
    }
}

/// Output report produced by `ImagePIISanitizer.sanitizeImage(...)`.
public struct ImageSanitizeReport: Equatable, Sendable {
    public let inputPath: String
    public let outputPath: String
    public let redactedItems: [ImageRedactionItem]
    public let detectedQRPayloads: [String]
    public let redactedQRCount: Int
    public let postAuditOCRText: String
    public let residualPIILeaks: [String]

    public var isClean: Bool {
        residualPIILeaks.isEmpty
    }
}

/// Errors thrown during image loading, Vision analysis, or sanitized image export.
public enum ImageSanitizeError: Error, LocalizedError, Sendable {
    case unreadableImage(String)
    case renderingFailed(String)
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadableImage(path):
            return "Unable to load image at \(path)"
        case let .renderingFailed(reason):
            return "Failed to render sanitized image: \(reason)"
        case let .exportFailed(path):
            return "Failed to write sanitized PNG to \(path)"
        }
    }
}

/// Character-level Vision OCR + QR PII redactor for evaluation fixture images.
///
/// Pipeline:
/// 1. Decodes image upright (applying EXIF orientation) into a fresh RGBA bitmap so all EXIF/TIFF/GPS metadata is stripped.
/// 2. Runs `VNRecognizeTextRequest` and locates exact character sub-boxes via `PIISanitizer.findSensitiveSpans`.
/// 3. Runs `VNDetectBarcodesRequest` to flag/redact personal or all QR codes.
/// 4. Fills each sensitive box with its locally sampled border background color (avoiding stark black blocks).
/// 5. Re-runs Vision OCR + `PIISanitizer.auditForResidualPII` on the exported image to verify zero residual PII leaks.
public enum ImagePIISanitizer {
    private static let personalQRHostNeedles: [String] = [
        "wxp://", "wx.tenpay.com", "u.wechat.com", "qr.alipay.com", "qm.qq.com"
    ]
    private static let personalQRQueryKeys: Set<String> = [
        "uid", "userid", "user_id", "openid", "unionid", "token", "access_token",
        "phone", "mobile", "tel", "card", "cardno", "account", "invite_uid"
    ]

    /// Audits an existing image on disk using Vision OCR + `PIISanitizer.auditForResidualPII` without modifying it.
    public static func auditImageForResidualPII(at imageURL: URL) throws -> [String] {
        let uprightImage = try loadUprightCGImage(from: imageURL)
        let lines = try recognizeTextObservations(in: uprightImage)
        let fullText = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        return PIISanitizer.auditForResidualPII(fullText)
    }

    /// Redacts PII text spans and flagged QR codes from `inputURL`, writes a metadata-stripped PNG to `outputURL`,
    /// and re-audits the exported image via Vision OCR.
    public static func sanitizeImage(
        at inputURL: URL,
        to outputURL: URL,
        options: ImageSanitizeOptions = ImageSanitizeOptions()
    ) throws -> ImageSanitizeReport {
        let uprightImage = try loadUprightCGImage(from: inputURL)
        let width = uprightImage.width
        let height = uprightImage.height
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)

        let textObservations = try recognizeTextObservations(in: uprightImage)
        let qrObservations = try detectQRObservations(in: uprightImage)

        var redactions: [ImageRedactionItem] = []

        for observation in textObservations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let lineText = candidate.string
            let spans = PIISanitizer.findSensitiveSpans(in: lineText, includeURLs: options.redactURLs)
            for span in spans {
                let normalizedBox: CGRect
                if let charBox = try? candidate.boundingBox(for: span.range)?.boundingBox {
                    normalizedBox = charBox
                } else {
                    normalizedBox = observation.boundingBox
                }
                let pixelRect = visionNormalizedToCGPixelRect(
                    normalizedBox,
                    imageWidth: CGFloat(width),
                    imageHeight: CGFloat(height),
                    padding: options.paddingPixels
                ).intersection(imageBounds)
                guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else { continue }
                redactions.append(ImageRedactionItem(
                    kind: span.kind,
                    label: span.kind,
                    pixelRect: pixelRect
                ))
            }
        }

        var detectedQRPayloads: [String] = []
        var redactedQRCount = 0
        for qr in qrObservations {
            let payload = qr.payloadStringValue ?? ""
            if !payload.isEmpty {
                detectedQRPayloads.append(payload)
            }
            if options.redactAllQRCodes || isPersonalOrSensitiveQRPayload(payload) {
                let pixelRect = visionNormalizedToCGPixelRect(
                    qr.boundingBox,
                    imageWidth: CGFloat(width),
                    imageHeight: CGFloat(height),
                    padding: options.paddingPixels
                ).intersection(imageBounds)
                if !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 {
                    redactions.append(ImageRedactionItem(
                        kind: "qr_code",
                        label: "qr_code",
                        pixelRect: pixelRect
                    ))
                    redactedQRCount += 1
                }
            }
        }

        let sanitizedCGImage = try applyBackgroundFillRedactions(
            to: uprightImage,
            redactions: redactions
        )

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeMetadataStrippedPNG(sanitizedCGImage, to: outputURL)

        // Post-export re-audit on the written file
        let reloaded = try loadUprightCGImage(from: outputURL)
        let postObservations = try recognizeTextObservations(in: reloaded)
        let postOCRText = postObservations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        var leaks = PIISanitizer.auditForResidualPII(postOCRText)
        if !options.redactURLs {
            leaks = leaks.filter { !$0.hasPrefix("Unredacted URL host") }
        }

        return ImageSanitizeReport(
            inputPath: inputURL.path,
            outputPath: outputURL.path,
            redactedItems: redactions,
            detectedQRPayloads: detectedQRPayloads,
            redactedQRCount: redactedQRCount,
            postAuditOCRText: postOCRText,
            residualPIILeaks: leaks
        )
    }

    /// Checks whether a QR code payload carries personal identifiers, payment/profile links, or unredacted PII.
    public static func isPersonalOrSensitiveQRPayload(_ payload: String) -> Bool {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        for needle in personalQRHostNeedles {
            if lowered.contains(needle) {
                return true
            }
        }
        if let components = URLComponents(string: trimmed), let items = components.queryItems {
            for item in items {
                if personalQRQueryKeys.contains(item.name.lowercased()) {
                    return true
                }
            }
        }
        let nonURLSpans = PIISanitizer.findSensitiveSpans(in: trimmed, includeURLs: false)
        return !nonURLSpans.isEmpty
    }

    // MARK: - Internal Imaging & Vision Helpers

    private static func loadUprightCGImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageSanitizeError.unreadableImage(url.path)
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let swapsDimensions: Bool = switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored: true
        default: false
        }
        let outWidth = swapsDimensions ? cgImage.height : cgImage.width
        let outHeight = swapsDimensions ? cgImage.width : cgImage.height

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: outWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ImageSanitizeError.renderingFailed("Unable to allocate upright RGBA CGContext")
        }

        applyOrientationTransform(orientation, width: CGFloat(outWidth), height: CGFloat(outHeight), to: ctx)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))

        guard let upright = ctx.makeImage() else {
            throw ImageSanitizeError.renderingFailed("Unable to materialize upright CGImage")
        }
        return upright
    }

    private static func applyOrientationTransform(
        _ orientation: CGImagePropertyOrientation,
        width: CGFloat,
        height: CGFloat,
        to ctx: CGContext
    ) {
        switch orientation {
        case .up:
            break
        case .upMirrored:
            ctx.translateBy(x: width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case .down:
            ctx.translateBy(x: width, y: height)
            ctx.rotate(by: .pi)
        case .downMirrored:
            ctx.translateBy(x: 0, y: height)
            ctx.scaleBy(x: 1, y: -1)
        case .leftMirrored:
            ctx.translateBy(x: width, y: height)
            ctx.rotate(by: -.pi / 2)
            ctx.scaleBy(x: -1, y: 1)
        case .right:
            ctx.translateBy(x: 0, y: height)
            ctx.rotate(by: -.pi / 2)
        case .rightMirrored:
            ctx.rotate(by: .pi / 2)
            ctx.scaleBy(x: -1, y: 1)
        case .left:
            ctx.translateBy(x: width, y: 0)
            ctx.rotate(by: .pi / 2)
        }
    }

    private static func recognizeTextObservations(in cgImage: CGImage) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results ?? []
    }

    private static func detectQRObservations(in cgImage: CGImage) throws -> [VNBarcodeObservation] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results ?? []
    }

    /// Vision uses bottom-left normalized coordinates [0, 1], matching CoreGraphics bottom-left pixel coordinates.
    private static func visionNormalizedToCGPixelRect(
        _ box: CGRect,
        imageWidth: CGFloat,
        imageHeight: CGFloat,
        padding: CGFloat
    ) -> CGRect {
        let raw = CGRect(
            x: box.origin.x * imageWidth,
            y: box.origin.y * imageHeight,
            width: box.size.width * imageWidth,
            height: box.size.height * imageHeight
        )
        return raw.insetBy(dx: -padding, dy: -max(2.0, padding * 0.75)).integral
    }

    private static func applyBackgroundFillRedactions(
        to image: CGImage,
        redactions: [ImageRedactionItem]
    ) throws -> CGImage {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let rawPtr = ctx.data else {
            throw ImageSanitizeError.renderingFailed("Unable to allocate redaction RGBA CGContext")
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let pixels = rawPtr.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        for item in redactions {
            let bgColor = sampleSurroundingBackgroundColor(
                aroundCGRect: item.pixelRect,
                pixels: pixels,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow
            )
            ctx.setFillColor(red: bgColor.r, green: bgColor.g, blue: bgColor.b, alpha: 1.0)
            ctx.fill(item.pixelRect)
        }

        guard let output = ctx.makeImage() else {
            throw ImageSanitizeError.renderingFailed("Unable to export redacted CGImage")
        }
        return output
    }

    /// Samples border pixels just outside `cgRect` (bottom-left CG coordinates) to estimate local background RGB.
    private static func sampleSurroundingBackgroundColor(
        aroundCGRect rect: CGRect,
        pixels: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let minX = max(0, Int(rect.minX) - 2)
        let maxX = min(width - 1, Int(rect.maxX) + 2)
        let cgMinY = max(0, Int(rect.minY) - 2)
        let cgMaxY = min(height - 1, Int(rect.maxY) + 2)

        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var count: Double = 0

        func sample(x: Int, cgY: Int) {
            guard x >= 0, x < width, cgY >= 0, cgY < height else { return }
            // In a standard bitmap CGContext, row 0 in memory is the top of the image (cgY == height - 1).
            let memY = (height - 1) - cgY
            let offset = memY * bytesPerRow + x * 4
            rSum += Double(pixels[offset]) / 255.0
            gSum += Double(pixels[offset + 1]) / 255.0
            bSum += Double(pixels[offset + 2]) / 255.0
            count += 1
        }

        let stepX = max(1, (maxX - minX) / 16)
        var x = minX
        while x <= maxX {
            sample(x: x, cgY: cgMinY)
            sample(x: x, cgY: cgMaxY)
            x += stepX
        }
        let stepY = max(1, (cgMaxY - cgMinY) / 8)
        var y = cgMinY
        while y <= cgMaxY {
            sample(x: minX, cgY: y)
            sample(x: maxX, cgY: y)
            y += stepY
        }

        guard count > 0 else { return (1.0, 1.0, 1.0) }
        return (CGFloat(rSum / count), CGFloat(gSum / count), CGFloat(bSum / count))
    }

    private static func writeMetadataStrippedPNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageSanitizeError.exportFailed(url.path)
        }
        // Empty properties dictionary guarantees no EXIF/TIFF/GPS/PNG text metadata is carried over.
        CGImageDestinationAddImage(dest, image, [:] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageSanitizeError.exportFailed(url.path)
        }
    }
}
