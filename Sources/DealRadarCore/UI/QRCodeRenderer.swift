import CoreImage
import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Pure CoreImage QR code renderer kept in `DealRadarExtensionKit` so SwiftUI views
/// never need to import `DealRadarAI` or Vision OCR just to display a scannable link QR code.
public enum QRCodeRenderer {
    /// Generates a sharp scannable QR code `CGImage` (cross-platform macOS + iOS).
    public static func generateCGImage(from text: String, dimension: CGFloat = 180) -> CGImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, dimension / max(output.extent.width, 1))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        return context.createCGImage(transformed, from: transformed.extent)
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
