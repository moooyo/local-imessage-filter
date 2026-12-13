import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Vision
#if canImport(AppKit)
import AppKit
#endif

public struct DetectedQRCode: Codable, Sendable, Equatable {
    public let payload: String
    public let imagePath: String

    public init(payload: String, imagePath: String) {
        self.payload = payload
        self.imagePath = imagePath
    }
}

public enum VisionOCRService {
    /// Decodes a `CGImage` directly via ImageIO (cross-platform macOS + iOS, low memory footprint).
    private static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func recognizeText(from imageURLs: [URL]) async -> String {
        guard !imageURLs.isEmpty else { return "" }
        var segments: [String] = []
        for url in imageURLs {
            if let text = await recognizeText(from: url), !text.isEmpty {
                segments.append(text)
            }
        }
        return segments.joined(separator: "\n---\n")
    }

    public static func recognizeText(from imageURL: URL) async -> String? {
        guard let cgImage = loadCGImage(from: imageURL) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let lines = (request.results ?? []).compactMap { observation in
                        observation.topCandidates(1).first?.string
                    }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Detects and decodes QR codes embedded inside pasted/received promotional images.
    public static func detectQRCodes(from imageURLs: [URL]) async -> [DetectedQRCode] {
        guard !imageURLs.isEmpty else { return [] }
        var detected: [DetectedQRCode] = []
        var seenPayloads = Set<String>()

        for url in imageURLs {
            let payloads = await detectQRCodes(from: url)
            for payload in payloads where !payload.isEmpty && !seenPayloads.contains(payload) {
                seenPayloads.insert(payload)
                detected.append(DetectedQRCode(payload: payload, imagePath: url.path))
            }
        }
        return detected
    }

    public static func detectQRCodes(from imageURL: URL) async -> [String] {
        guard let cgImage = loadCGImage(from: imageURL) else {
            return []
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let payloads = (request.results ?? [])
                        .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    continuation.resume(returning: payloads)
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }
    }

    /// Generates a sharp scannable QR code `CGImage` (cross-platform macOS + iOS).
    public static func generateQRCodeCGImage(from text: String, dimension: CGFloat = 180) -> CGImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else { return nil }
        let scale = max(1, dimension / max(output.extent.width, 1))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        return context.createCGImage(transformed, from: transformed.extent)
    }

    #if canImport(AppKit)
    /// Generates a sharp scannable QR code `NSImage` for macOS views.
    public static func generateQRCodeImage(from text: String, dimension: CGFloat = 180) -> NSImage? {
        guard let cgImage = generateQRCodeCGImage(from: text, dimension: dimension) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
    }
    #endif
}
