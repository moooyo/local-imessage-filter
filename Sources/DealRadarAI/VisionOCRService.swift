import CoreGraphics
import Foundation
import ImageIO
import Vision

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
}
