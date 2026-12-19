import CoreImage
import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Pure CoreImage QR code renderer kept in `DealRadarCore` so SwiftUI views
/// never need to import `DealRadarAI` or Vision OCR just to display a scannable link QR code.
public enum QRCodeRenderer {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])
    private nonisolated(unsafe) static let cgImageCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 128
        return cache
    }()

    /// Generates a sharp scannable QR code `CGImage` (memoized by dimension + payload).
    public static func generateCGImage(from text: String, dimension: CGFloat = 180) -> CGImage? {
        let key = "\(Int(dimension.rounded()))|\(text)" as NSString
        if let cached = cgImageCache.object(forKey: key) {
            return cached
        }
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let rawOutput = filter.outputImage else { return nil }
        // Trim CIQRCodeGenerator's 1-module built-in border so the SwiftUI white safe zone controls exact quiet-zone geometry.
        let cropped = rawOutput.extent.width > 4
            ? rawOutput.cropped(to: rawOutput.extent.insetBy(dx: 1, dy: 1))
            : rawOutput
        let moduleWidth = max(cropped.extent.width, 1)
        let scale = max(1, floor(dimension * 2 / moduleWidth))
        let transformed = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = ciContext.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        cgImageCache.setObject(image, forKey: key)
        return image
    }

    #if canImport(AppKit)
    /// Generates a sharp scannable QR code `NSImage` for macOS views.
    public static func generateNSImage(from text: String, dimension: CGFloat = 180) -> NSImage? {
        guard let cgImage = generateCGImage(from: text, dimension: dimension) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
    }
    #endif
}
