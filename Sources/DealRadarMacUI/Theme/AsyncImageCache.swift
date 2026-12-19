import DealRadarCore
import Foundation
import ImageIO

/// Shared Gregorian calendars and pure-integer CivilDate day-distance helpers to eliminate
/// per-row `Calendar(identifier: .gregorian)` allocations across SwiftUI list views.
enum DRCalendar {
    static let gregorian = Calendar(identifier: .gregorian)
    static let gmt: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    static func local() -> Calendar {
        var cal = gregorian
        cal.timeZone = .current
        return cal
    }

    static func dayDistance(from start: CivilDate, to end: CivilDate) -> Int {
        guard let s = gmt.date(from: DateComponents(year: start.year, month: start.month, day: start.day)),
              let e = gmt.date(from: DateComponents(year: end.year, month: end.month, day: end.day)) else {
            return 0
        }
        return gmt.dateComponents([.day], from: s, to: e).day ?? 0
    }
}

#if canImport(AppKit)
import AppKit

/// Bounded in-memory cache for decoded poster images and downsampled thumbnails.
/// Keeps synchronous disk reads and multi-megapixel bitmap decoding out of SwiftUI `body`.
@MainActor
enum PosterImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 96
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    static func cachedImage(for url: URL, maxPixelSize: CGFloat?) -> NSImage? {
        cache.object(forKey: cacheKey(url: url, maxPixelSize: maxPixelSize))
    }

    /// Returns a cached image in O(1), or decodes and caches it once on miss.
    /// Safe to call from `init` / one-shot loaders so interactive gestures and redraws never re-decode.
    static func cachedOrLoad(for url: URL, maxPixelSize: CGFloat? = nil) -> NSImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let image = Self.decodeImage(from: url, maxPixelSize: maxPixelSize)
        if let image {
            cache.setObject(image, forKey: key, cost: estimatedCost(of: image))
        }
        return image
    }

    static func loadImage(for url: URL, maxPixelSize: CGFloat? = nil) async -> NSImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeImage(from: url, maxPixelSize: maxPixelSize)
        }.value
        if let image {
            cache.setObject(image, forKey: key, cost: estimatedCost(of: image))
        }
        return image
    }

    /// Synchronously decodes a downsampled thumbnail from in-memory `Data` (for immediate paste feedback)
    /// or off-main-thread via `loadThumbnail(from:maxPixelSize:)`.
    nonisolated static func decodeThumbnail(from data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded())),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private nonisolated static func decodeImage(from url: URL, maxPixelSize: CGFloat?) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        if let maxPixelSize {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded())),
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        return NSImage(contentsOf: url)
    }

    private static func cacheKey(url: URL, maxPixelSize: CGFloat?) -> NSString {
        if let maxPixelSize {
            return "\(url.path)#\(Int(maxPixelSize.rounded()))" as NSString
        }
        return "\(url.path)#full" as NSString
    }

    private static func estimatedCost(of image: NSImage) -> Int {
        let w = max(1, Int(image.size.width))
        let h = max(1, Int(image.size.height))
        return w * h * 4
    }
}
#endif
