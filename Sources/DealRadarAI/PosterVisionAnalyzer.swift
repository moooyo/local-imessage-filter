import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Single-pass Vision perception engine: decodes each image ONCE (with EXIF orientation applied and
/// longest edge capped at 1600px) and runs `[VNRecognizeTextRequest, VNDetectBarcodesRequest]` inside
/// a single `VNImageRequestHandler.perform(...)` call, then clusters spatial boxes & QRs via `PosterLayoutClusterer`.
public enum PosterVisionAnalyzer {
    private static func loadNormalizedCGImage(from url: URL, maxPixelDimension: Int = 1600) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumb
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func analyze(imageURLs: [URL]) async -> [AnalyzedPosterImage] {
        guard !imageURLs.isEmpty else { return [] }
        if imageURLs.count == 1 {
            return [await analyze(imageURL: imageURLs[0])]
        }
        return await withTaskGroup(of: (Int, AnalyzedPosterImage).self) { group in
            for (idx, url) in imageURLs.enumerated() {
                group.addTask {
                    (idx, await analyze(imageURL: url))
                }
            }
            var ordered = Array<AnalyzedPosterImage?>(repeating: nil, count: imageURLs.count)
            for await (idx, analyzed) in group {
                ordered[idx] = analyzed
            }
            return ordered.compactMap { $0 }
        }
    }

    public static func analyze(imageURL: URL) async -> AnalyzedPosterImage {
        guard let cgImage = loadNormalizedCGImage(from: imageURL) else {
            return AnalyzedPosterImage(
                imagePath: imageURL.path,
                rawTextBoxes: [],
                qrCodes: [],
                regions: [],
                renderedText: ""
            )
        }

        let imagePath = imageURL.path
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let textRequest = VNRecognizeTextRequest()
                textRequest.recognitionLevel = .accurate
                textRequest.usesLanguageCorrection = true
                textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

                let barcodeRequest = VNDetectBarcodesRequest()
                barcodeRequest.symbologies = [.qr]

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([textRequest, barcodeRequest])
                } catch {
                    // Attempt text-only fallback if barcode detector fails on an exotic pixel format.
                    try? handler.perform([textRequest])
                }

                let textBoxes: [SpatialTextBox] = (textRequest.results ?? []).compactMap { obs in
                    guard let top = obs.topCandidates(1).first else { return nil }
                    let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    let b = obs.boundingBox
                    let rect = NormalizedRect.fromVisionBottomLeft(
                        x: Double(b.origin.x),
                        y: Double(b.origin.y),
                        width: Double(b.size.width),
                        height: Double(b.size.height)
                    )
                    return SpatialTextBox(text: trimmed, box: rect, confidence: top.confidence)
                }

                var seenPayloads = Set<String>()
                let qrCodes: [SpatialQRCode] = (barcodeRequest.results ?? []).compactMap { obs in
                    guard let payload = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !payload.isEmpty,
                          seenPayloads.insert(payload).inserted else {
                        return nil
                    }
                    let b = obs.boundingBox
                    let rect = NormalizedRect.fromVisionBottomLeft(
                        x: Double(b.origin.x),
                        y: Double(b.origin.y),
                        width: Double(b.size.width),
                        height: Double(b.size.height)
                    )
                    return SpatialQRCode(payload: payload, box: rect, imagePath: imagePath)
                }

                let analyzed = PosterLayoutClusterer.cluster(
                    imagePath: imagePath,
                    textBoxes: textBoxes,
                    qrCodes: qrCodes
                )
                continuation.resume(returning: analyzed)
            }
        }
    }
}
