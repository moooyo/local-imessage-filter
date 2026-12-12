import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Visual brand identity metadata for a canonical financial or travel issuer.
public struct IssuerBrandStyle: Sendable, Hashable {
    public let canonicalName: String
    public let assetSlug: String?
    public let brandHex: UInt32
    public let shortMonogram: String

    public init(
        canonicalName: String,
        assetSlug: String?,
        brandHex: UInt32,
        shortMonogram: String
    ) {
        self.canonicalName = canonicalName
        self.assetSlug = assetSlug
        self.brandHex = brandHex
        self.shortMonogram = shortMonogram
    }

    public var brandColor: Color {
        Color(hexRGB: brandHex)
    }
}

private final class CGImageCacheBox: @unchecked Sendable {
    let image: CGImage?

    init(_ image: CGImage?) {
        self.image = image
    }
}

private final class IssuerLogoMemoryCache: @unchecked Sendable {
    static let shared = IssuerLogoMemoryCache()

    private let cache: NSCache<NSString, CGImageCacheBox> = {
        let cache = NSCache<NSString, CGImageCacheBox>()
        cache.countLimit = 128
        return cache
    }()

    func image(forSlug slug: String, loader: () -> CGImage?) -> CGImage? {
        let key = slug as NSString
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        let decoded = loader()
        cache.setObject(CGImageCacheBox(decoded), forKey: key)
        return decoded
    }
}

/// Brand catalog and in-memory cached logo loader covering all canonical issuers
/// registered in `IssuerRegistry`.
public enum IssuerBrandCatalog {
    public static let allStyles: [IssuerBrandStyle] = [
        // MARK: Banks (20)
        IssuerBrandStyle(canonicalName: "招商银行", assetSlug: "cmb", brandHex: 0xC8102E, shortMonogram: "招"),
        IssuerBrandStyle(canonicalName: "中国工商银行", assetSlug: "icbc", brandHex: 0xC7000B, shortMonogram: "工"),
        IssuerBrandStyle(canonicalName: "中国建设银行", assetSlug: "ccb", brandHex: 0x0066B3, shortMonogram: "建"),
        IssuerBrandStyle(canonicalName: "中国农业银行", assetSlug: "abc", brandHex: 0x009975, shortMonogram: "农"),
        IssuerBrandStyle(canonicalName: "中国银行", assetSlug: "boc", brandHex: 0xB81C22, shortMonogram: "中"),
        IssuerBrandStyle(canonicalName: "交通银行", assetSlug: "bankcomm", brandHex: 0x00367A, shortMonogram: "交"),
        IssuerBrandStyle(canonicalName: "兴业银行", assetSlug: "cib", brandHex: 0x004098, shortMonogram: "兴"),
        IssuerBrandStyle(canonicalName: "中信银行", assetSlug: "citic", brandHex: 0xD7000F, shortMonogram: "信"),
        IssuerBrandStyle(canonicalName: "浦发银行", assetSlug: "spdb", brandHex: 0x00338D, shortMonogram: "浦"),
        IssuerBrandStyle(canonicalName: "广发银行", assetSlug: "cgb", brandHex: 0xD70029, shortMonogram: "广"),
        IssuerBrandStyle(canonicalName: "平安银行", assetSlug: "pingan", brandHex: 0xFF5500, shortMonogram: "平"),
        IssuerBrandStyle(canonicalName: "中国光大银行", assetSlug: "ceb", brandHex: 0x6E2C91, shortMonogram: "光"),
        IssuerBrandStyle(canonicalName: "中国民生银行", assetSlug: "cmbc", brandHex: 0x00A19B, shortMonogram: "民"),
        IssuerBrandStyle(canonicalName: "华夏银行", assetSlug: "hxb", brandHex: 0xD71920, shortMonogram: "华"),
        IssuerBrandStyle(canonicalName: "中国邮政储蓄银行", assetSlug: "psbc", brandHex: 0x007A33, shortMonogram: "邮"),
        IssuerBrandStyle(canonicalName: "上海银行", assetSlug: "bosc", brandHex: 0x004B97, shortMonogram: "沪"),
        IssuerBrandStyle(canonicalName: "北京银行", assetSlug: "bob", brandHex: 0xD9232E, shortMonogram: "京"),
        IssuerBrandStyle(canonicalName: "汇丰银行", assetSlug: "hsbc", brandHex: 0xDB0011, shortMonogram: "汇"),
        IssuerBrandStyle(canonicalName: "渣打银行", assetSlug: "sc", brandHex: 0x0072AA, shortMonogram: "渣"),
        IssuerBrandStyle(canonicalName: "恒生银行", assetSlug: "hangseng", brandHex: 0x008556, shortMonogram: "恒"),
        IssuerBrandStyle(canonicalName: "华兴银行", assetSlug: nil, brandHex: 0xC8102E, shortMonogram: "兴"),
        IssuerBrandStyle(canonicalName: "汇立银行", assetSlug: nil, brandHex: 0x00A8E8, shortMonogram: "汇立"),

        // MARK: Card Networks (5)
        IssuerBrandStyle(canonicalName: "美国运通", assetSlug: "amex", brandHex: 0x006FCF, shortMonogram: "AE"),
        IssuerBrandStyle(canonicalName: "Visa", assetSlug: "visa", brandHex: 0x1A1F71, shortMonogram: "V"),
        IssuerBrandStyle(canonicalName: "万事达", assetSlug: "mastercard", brandHex: 0xEB001B, shortMonogram: "MC"),
        IssuerBrandStyle(canonicalName: "JCB", assetSlug: "jcb", brandHex: 0x0E4C96, shortMonogram: "JCB"),
        IssuerBrandStyle(canonicalName: "中国银联", assetSlug: "unionpay", brandHex: 0x007B84, shortMonogram: "银"),

        // MARK: Payment Platforms (8)
        IssuerBrandStyle(canonicalName: "微信支付", assetSlug: "wechatpay", brandHex: 0x07C160, shortMonogram: "微"),
        IssuerBrandStyle(canonicalName: "支付宝", assetSlug: "alipay", brandHex: 0x1677FF, shortMonogram: "支"),
        IssuerBrandStyle(canonicalName: "AlipayHK", assetSlug: nil, brandHex: 0x0066FF, shortMonogram: "HK"),
        IssuerBrandStyle(canonicalName: "云闪付", assetSlug: "cloudquickpass", brandHex: 0xE60012, shortMonogram: "云"),
        IssuerBrandStyle(canonicalName: "抖音支付", assetSlug: "douyinpay", brandHex: 0x161823, shortMonogram: "抖"),
        IssuerBrandStyle(canonicalName: "京东支付", assetSlug: "jdpay", brandHex: 0xE1251B, shortMonogram: "京"),
        IssuerBrandStyle(canonicalName: "美团支付", assetSlug: "meituanpay", brandHex: 0xFFC300, shortMonogram: "美"),
        IssuerBrandStyle(canonicalName: "Apple Pay", assetSlug: "applepay", brandHex: 0x111111, shortMonogram: "Pay"),
        IssuerBrandStyle(canonicalName: "数字人民币", assetSlug: "ecny", brandHex: 0xC8102E, shortMonogram: "数"),

        // MARK: Airlines (11)
        IssuerBrandStyle(canonicalName: "中国国航", assetSlug: "airchina", brandHex: 0xD71920, shortMonogram: "国航"),
        IssuerBrandStyle(canonicalName: "中国南方航空", assetSlug: "csair", brandHex: 0x008CD6, shortMonogram: "南航"),
        IssuerBrandStyle(canonicalName: "中国东方航空", assetSlug: "ceair", brandHex: 0xD71A21, shortMonogram: "东航"),
        IssuerBrandStyle(canonicalName: "海南航空", assetSlug: "hnair", brandHex: 0xD71920, shortMonogram: "海航"),
        IssuerBrandStyle(canonicalName: "厦门航空", assetSlug: "xiamenair", brandHex: 0x0072BC, shortMonogram: "厦航"),
        IssuerBrandStyle(canonicalName: "深圳航空", assetSlug: "shenzhenair", brandHex: 0xD71920, shortMonogram: "深航"),
        IssuerBrandStyle(canonicalName: "四川航空", assetSlug: "sichuanair", brandHex: 0xC8102E, shortMonogram: "川航"),
        IssuerBrandStyle(canonicalName: "国泰航空", assetSlug: "cathaypacific", brandHex: 0x006564, shortMonogram: "国泰"),
        IssuerBrandStyle(canonicalName: "吉祥航空", assetSlug: "juneyaoair", brandHex: 0x9E1B32, shortMonogram: "吉祥"),
        IssuerBrandStyle(canonicalName: "春秋航空", assetSlug: "springair", brandHex: 0x008A45, shortMonogram: "春秋"),
        IssuerBrandStyle(canonicalName: "全日空", assetSlug: "ana", brandHex: 0x13448F, shortMonogram: "ANA")
    ]

    private static let stylesByCanonicalName: [String: IssuerBrandStyle] = {
        Dictionary(uniqueKeysWithValues: allStyles.map { ($0.canonicalName, $0) })
    }()

    /// Resolves any canonical issuer name, known alias, or regional branch variant
    /// into its `IssuerBrandStyle`, returning `nil` for open-world unseen issuers.
    public static func style(for rawIssuer: String) -> IssuerBrandStyle? {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = stylesByCanonicalName[trimmed] {
            return exact
        }
        if let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: trimmed)?.canonicalName {
            return stylesByCanonicalName[canonical]
        }
        return nil
    }

    /// Loads and caches the official `CGImage` logo for a canonical issuer or alias.
    public static func cgImage(for rawIssuer: String) -> CGImage? {
        guard let slug = style(for: rawIssuer)?.assetSlug else { return nil }
        return cgImage(forAssetSlug: slug)
    }

    /// Loads and caches the official `CGImage` logo for an asset slug from `Bundle.module`.
    public static func cgImage(forAssetSlug slug: String) -> CGImage? {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return IssuerLogoMemoryCache.shared.image(forSlug: trimmed) {
            decodeLogoFromBundle(slug: trimmed)
        }
    }

    /// Returns a SwiftUI `Image` backed by the cached official `CGImage` when available.
    public static func swiftUIImage(for rawIssuer: String) -> Image? {
        guard let cgImage = cgImage(for: rawIssuer) else { return nil }
        return Image(decorative: cgImage, scale: 2.0, orientation: .up)
    }

    /// Derives a concise monogram for open-world unseen issuers (e.g., `"南京银行"` -> `"南"`, `"DBS"` -> `"DB"`).
    public static func fallbackMonogram(for rawIssuer: String) -> String? {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isPureASCII = trimmed.unicodeScalars.allSatisfy(\.isASCII)
        if isPureASCII {
            let letters = trimmed.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard !letters.isEmpty else { return nil }
            return String(letters.prefix(2)).uppercased()
        }
        return String(trimmed.prefix(1))
    }

    /// Returns a subtle domain-aligned tint color for unseen open-world issuers.
    public static func fallbackTint(for domain: DealDomain?) -> Color {
        switch domain {
        case .bank:
            return Color(hexRGB: 0x2563EB)
        case .cardNetwork:
            return Color(hexRGB: 0x4F46E5)
        case .payment:
            return Color(hexRGB: 0x0D9488)
        case .airline:
            return Color(hexRGB: 0x0284C7)
        case nil:
            return Color(hexRGB: 0x64748B)
        }
    }

    private static func decodeLogoFromBundle(slug: String) -> CGImage? {
        let url =
            Bundle.module.url(forResource: slug, withExtension: "png", subdirectory: "IssuerLogos")
            ?? Bundle.module.url(forResource: slug, withExtension: "png")
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
}

/// Cross-platform issuer brand badge rendering the official built-in logo when available
/// and gracefully falling back to a branded tinted monogram or domain SF Symbol for
/// open-world unseen institutions.
public struct IssuerBrandBadge: View {
    public let issuerName: String
    public let domain: DealDomain?
    public let size: CGFloat

    #if canImport(WidgetKit)
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode
    #endif

    private var prefersMonochromeWidgetStyle: Bool {
        #if canImport(WidgetKit)
        widgetRenderingMode != .fullColor
        #else
        false
        #endif
    }

    public init(
        issuerName: String,
        domain: DealDomain? = nil,
        size: CGFloat = 20
    ) {
        self.issuerName = issuerName
        self.domain = domain
        self.size = size
    }

    public var body: some View {
        let resolvedStyle = IssuerBrandCatalog.style(for: issuerName)
        let cornerRadius = max(4, size * 0.24)
        let borderWidth = max(0.5, size * 0.03)

        Group {
            if !prefersMonochromeWidgetStyle,
               let slug = resolvedStyle?.assetSlug,
               let cgImage = IssuerBrandCatalog.cgImage(forAssetSlug: slug) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white)
                    .overlay {
                        Image(decorative: cgImage, scale: 2.0, orientation: .up)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(size * 0.04)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: borderWidth)
                    }
            } else if let resolvedStyle {
                monogramBadge(
                    text: resolvedStyle.shortMonogram,
                    tint: resolvedStyle.brandColor,
                    borderWidth: borderWidth
                )
            } else {
                fallbackBadge(borderWidth: borderWidth)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func monogramBadge(text: String, tint: Color, borderWidth: CGFloat) -> some View {
        let fillOpacity: Double = prefersMonochromeWidgetStyle ? 0.12 : 0.14
        let strokeOpacity: Double = prefersMonochromeWidgetStyle ? 0.32 : 0.24
        Circle()
            .fill(prefersMonochromeWidgetStyle ? Color.primary.opacity(fillOpacity) : tint.opacity(fillOpacity))
            .overlay {
                Text(text)
                    .font(.system(
                        size: monogramFontSize(for: text),
                        weight: .semibold,
                        design: .rounded
                    ))
                    .foregroundStyle(prefersMonochromeWidgetStyle ? Color.primary : tint)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .overlay {
                Circle()
                    .strokeBorder(
                        prefersMonochromeWidgetStyle ? Color.primary.opacity(strokeOpacity) : tint.opacity(strokeOpacity),
                        lineWidth: borderWidth
                    )
            }
    }

    @ViewBuilder
    private func fallbackBadge(borderWidth: CGFloat) -> some View {
        let tint = IssuerBrandCatalog.fallbackTint(for: domain)
        let trimmed = issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGenericDomainLabel = domain.map { $0.displayName == trimmed } ?? false
        let fillColor = prefersMonochromeWidgetStyle ? Color.primary.opacity(0.12) : tint.opacity(0.14)
        let foregroundColor = prefersMonochromeWidgetStyle ? Color.primary : tint
        let strokeColor = prefersMonochromeWidgetStyle ? Color.primary.opacity(0.32) : tint.opacity(0.24)

        Circle()
            .fill(fillColor)
            .overlay {
                if !isGenericDomainLabel,
                   let monogram = IssuerBrandCatalog.fallbackMonogram(for: trimmed) {
                    Text(monogram)
                        .font(.system(
                            size: monogramFontSize(for: monogram),
                            weight: .semibold,
                            design: .rounded
                        ))
                        .foregroundStyle(foregroundColor)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                } else {
                    Image(systemName: domain?.symbolName ?? "building.columns")
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(foregroundColor)
                }
            }
            .overlay {
                Circle()
                    .strokeBorder(strokeColor, lineWidth: borderWidth)
            }
    }

    private func monogramFontSize(for text: String) -> CGFloat {
        switch text.count {
        case 0, 1:
            return size * 0.52
        case 2:
            return size * 0.38
        default:
            return size * 0.30
        }
    }
}

private extension Color {
    init(hexRGB: UInt32) {
        let r = Double((hexRGB >> 16) & 0xFF) / 255.0
        let g = Double((hexRGB >> 8) & 0xFF) / 255.0
        let b = Double(hexRGB & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}
