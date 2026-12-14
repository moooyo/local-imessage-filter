// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DealRadar",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v26),
        .iOS(.v26)
    ],
    products: [
        .library(name: "DealRadarExtensionKit", targets: ["DealRadarExtensionKit"]),
        .library(name: "DealRadarDomain", targets: ["DealRadarDomain"]),
        .library(name: "DealRadarCore", targets: ["DealRadarCore"]),
        .library(name: "DealRadarAI", targets: ["DealRadarAI"]),
        .library(name: "DealRadarWebIngestion", targets: ["DealRadarWebIngestion"]),
        .library(name: "DealRadarSync", targets: ["DealRadarSync"]),
        .library(name: "DealRadarAppCore", targets: ["DealRadarAppCore"]),
        .library(name: "DealRadarMacIngestion", targets: ["DealRadarMacIngestion"]),
        .executable(name: "DealRadar", targets: ["DealRadar"]),
        .executable(name: "DealRadarEval", targets: ["DealRadarEval"]),
        .executable(name: "DealRadarOps", targets: ["DealRadarOps"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.4.0")
    ],
    targets: [
        // Zero-heavy-dependency shared kit linked by memory-capped WidgetKit & Share extensions
        // (no GRDB, no WebKit, no Vision/AI, no C/zstd, no WeChat decryptor, no airline scrapers).
        .target(
            name: "DealRadarExtensionKit",
            path: "Sources/DealRadarExtensionKit",
            resources: [
                .copy("Resources/IssuerLogos")
            ]
        ),
        // Pure-Swift domain models, deterministic services, and AI pipeline contracts
        // (zero GRDB, zero Keychain, zero Vision, zero FoundationModels, zero SwiftUI).
        .target(
            name: "DealRadarDomain",
            dependencies: ["DealRadarExtensionKit"],
            path: "Sources/DealRadarDomain"
        ),
        .target(
            name: "CZstdDecompress",
            path: "Sources/CZstdDecompress",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [
                .define("ZSTD_DISABLE_ASM", to: "1")
            ]
        ),
        // Storage (GRDB), Keychain, IngestionEngine, MileageOperationsService, and Transactions
        // (zero Vision, zero FoundationModels, zero LLM HTTP, zero WebKit, zero airline scrapers).
        .target(
            name: "DealRadarCore",
            dependencies: [
                "DealRadarDomain",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/DealRadarCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        // Cross-platform (macOS + iOS) WebKit & airline portal ingestion module:
        // AirlineWebScraper, AirlineMileageAPIClient, per-airline JSON adapters, and SSRF-hardened URLMetadataService.
        .target(
            name: "DealRadarWebIngestion",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadarWebIngestion"
        ),
        // Sibling AI module: Vision OCR/QR, Apple FoundationModels, Cloud/LAN HTTP backends, and 5-stage validation
        // (depends ONLY on DealRadarDomain — zero GRDB, zero Keychain, zero ProcessInfo.environment, zero UI).
        .target(
            name: "DealRadarAI",
            dependencies: ["DealRadarDomain"],
            path: "Sources/DealRadarAI"
        ),
        .target(
            name: "DealRadarSync",
            dependencies: ["DealRadarExtensionKit", "DealRadarCore"],
            path: "Sources/DealRadarSync"
        ),
        // Cross-platform (macOS + iOS) shared application controllers, service wiring,
        // toast presenter, sync lifecycle store, and mileage workspace store (zero AppKit/UIKit).
        .target(
            name: "DealRadarAppCore",
            dependencies: ["DealRadarCore", "DealRadarSync", "DealRadarWebIngestion"],
            path: "Sources/DealRadarAppCore"
        ),
        // macOS-only local ingestion library (iMessage chat.db + WeChat SQLCipher VFS/zstd/image decoder).
        .target(
            name: "DealRadarMacIngestion",
            dependencies: ["DealRadarCore", "CZstdDecompress"],
            path: "Sources/DealRadarMacIngestion",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "DealRadar",
            dependencies: ["DealRadarCore", "DealRadarAI", "DealRadarWebIngestion", "DealRadarSync", "DealRadarAppCore", "DealRadarMacIngestion"],
            path: "Sources/DealRadar",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "DealRadarEval",
            dependencies: ["DealRadarCore", "DealRadarAI"],
            path: "Sources/DealRadarEval"
        ),
        .executableTarget(
            name: "DealRadarOps",
            dependencies: ["DealRadarCore", "DealRadarAI", "DealRadarMacIngestion"],
            path: "Sources/DealRadarOps"
        ),
        .testTarget(
            name: "DealRadarTests",
            dependencies: [
                "DealRadarExtensionKit",
                "DealRadarDomain",
                "DealRadarCore",
                "DealRadarAI",
                "DealRadarWebIngestion",
                "DealRadarSync",
                "DealRadarAppCore",
                "DealRadarMacIngestion",
                "DealRadarEval"
            ],
            path: "Tests/DealRadarTests"
        )
    ]
)
