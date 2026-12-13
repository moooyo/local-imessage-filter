import Foundation

/// Convenience facade over single-pass `PosterVisionAnalyzer` for callers requesting flat OCR text or QR codes.
public enum VisionOCRService {
    public static func analyzeImages(from imageURLs: [URL]) async -> [AnalyzedPosterImage] {
        await PosterVisionAnalyzer.analyze(imageURLs: imageURLs)
    }

    public static func recognizeText(from imageURLs: [URL]) async -> String {
        guard !imageURLs.isEmpty else { return "" }
        let analyzed = await PosterVisionAnalyzer.analyze(imageURLs: imageURLs)
        return analyzed
            .map { $0.renderedText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n---\n")
    }

    public static func recognizeText(from imageURL: URL) async -> String? {
        let analyzed = await PosterVisionAnalyzer.analyze(imageURL: imageURL)
        let text = analyzed.renderedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public static func detectQRCodes(from imageURLs: [URL]) async -> [DetectedQRCode] {
        guard !imageURLs.isEmpty else { return [] }
        let analyzed = await PosterVisionAnalyzer.analyze(imageURLs: imageURLs)
        var detected: [DetectedQRCode] = []
        var seenPayloads = Set<String>()
        for img in analyzed {
            for qr in img.qrCodes where !qr.payload.isEmpty && seenPayloads.insert(qr.payload).inserted {
                detected.append(qr.asDetectedQRCode)
            }
        }
        return detected
    }

    public static func detectQRCodes(from imageURL: URL) async -> [String] {
        let analyzed = await PosterVisionAnalyzer.analyze(imageURL: imageURL)
        return analyzed.qrCodes.map(\.payload)
    }
}
