import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import DealRadarCore

@Suite("DealRadar Issuer Brand Badge & Logo Pack Tests")
struct DealRadarIssuerBrandBadgeTests {

    @Test("All 44 canonical issuers in IssuerRegistry have complete brand styles and unique asset slugs")
    func allCanonicalIssuersHaveBrandStyles() {
        let canonicalIssuers = IssuerRegistry.allIssuers
        #expect(canonicalIssuers.count == 44)
        #expect(IssuerBrandCatalog.allStyles.count == canonicalIssuers.count)

        var seenSlugs: Set<String> = []
        for issuer in canonicalIssuers {
            let style = IssuerBrandCatalog.style(for: issuer.canonicalName)
            #expect(style != nil, "Missing IssuerBrandStyle for canonical issuer: \(issuer.canonicalName)")
            guard let style else { continue }

            #expect(style.canonicalName == issuer.canonicalName)
            #expect(!style.shortMonogram.isEmpty, "Empty shortMonogram for \(issuer.canonicalName)")

            if let slug = style.assetSlug {
                #expect(!slug.isEmpty)
                let inserted = seenSlugs.insert(slug).inserted
                #expect(inserted, "Duplicate assetSlug '\(slug)' for \(issuer.canonicalName)")
            }
        }
    }

    @Test("Every configured issuer assetSlug decodes a real >= 64px CGImage from Bundle.module")
    func allOfficialLogoAssetsLoadFromBundle() {
        let stylesWithAssets = IssuerBrandCatalog.allStyles.filter { $0.assetSlug != nil }
        #expect(stylesWithAssets.count == 44)

        for style in stylesWithAssets {
            guard let slug = style.assetSlug else { continue }
            let image = IssuerBrandCatalog.cgImage(forAssetSlug: slug)
            #expect(image != nil, "Failed to load bundled logo PNG for \(style.canonicalName) (\(slug).png)")
            if let image {
                #expect(image.width >= 64, "Logo \(slug).png width too small: \(image.width)")
                #expect(image.height >= 64, "Logo \(slug).png height too small: \(image.height)")
                #expect(image.width == 128 && image.height == 128, "Expected normalized 128x128 PNG for \(slug).png, got \(image.width)x\(image.height)")
            }
        }
    }

    @Test("Aliases and regional branch names resolve to canonical brand styles and share cached CGImages")
    func aliasesResolveAndCache() {
        let aliasPairs: [(alias: String, canonical: String)] = [
            ("招行", "招商银行"),
            ("买单吧", "交通银行"),
            ("国航", "中国国航"),
            ("深圳农行", "中国农业银行"),
            ("银联", "中国银联"),
            ("云闪付app", "云闪付"),
            ("amex", "美国运通"),
            ("微信立减金", "微信支付"),
            ("e-cny", "数字人民币"),
            ("东航", "中国东方航空")
        ]

        for (alias, canonical) in aliasPairs {
            let aliasStyle = IssuerBrandCatalog.style(for: alias)
            let canonicalStyle = IssuerBrandCatalog.style(for: canonical)
            #expect(aliasStyle != nil, "Alias '\(alias)' failed to resolve")
            #expect(aliasStyle == canonicalStyle, "Alias '\(alias)' did not match canonical '\(canonical)'")

            let canonicalImage = IssuerBrandCatalog.cgImage(for: canonical)
            let aliasImage = IssuerBrandCatalog.cgImage(for: alias)
            #expect(canonicalImage != nil)
            #expect(aliasImage != nil)
            if let canonicalImage, let aliasImage {
                #expect(canonicalImage === aliasImage, "Expected cached CGImage reuse for alias '\(alias)'")
            }
            #expect(IssuerBrandCatalog.swiftUIImage(for: alias) != nil)
        }
    }

    @Test("Open-world unseen issuers and empty inputs fall back cleanly without crashing")
    @MainActor
    func openWorldFallbackSafety() {
        for unseen in ["南京银行", "宁波银行", "新加坡航空", "DBS", "", "   "] {
            #expect(IssuerBrandCatalog.style(for: unseen) == nil)
            #expect(IssuerBrandCatalog.cgImage(for: unseen) == nil)
            #expect(IssuerBrandCatalog.swiftUIImage(for: unseen) == nil)
        }

        #expect(IssuerBrandCatalog.fallbackMonogram(for: "南京银行") == "南")
        #expect(IssuerBrandCatalog.fallbackMonogram(for: "DBS") == "DB")
        #expect(IssuerBrandCatalog.fallbackMonogram(for: "   ") == nil)

        // Ensure view construction works cleanly for known, alias, unseen, and empty inputs.
        _ = IssuerBrandBadge(issuerName: "招商银行", domain: .bank, size: 20)
        _ = IssuerBrandBadge(issuerName: "招行", domain: .bank, size: 24)
        _ = IssuerBrandBadge(issuerName: "南京银行", domain: .bank, size: 20)
        _ = IssuerBrandBadge(issuerName: "银行", domain: .bank, size: 20)
        _ = IssuerBrandBadge(issuerName: "", domain: nil, size: 16)
    }
}
