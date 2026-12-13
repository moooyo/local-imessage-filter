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
        .library(name: "DealRadarCore", targets: ["DealRadarCore"]),
        .library(name: "DealRadarSync", targets: ["DealRadarSync"]),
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
        .target(
            name: "CZstdDecompress",
            path: "Sources/CZstdDecompress",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [
                .define("ZSTD_DISABLE_ASM", to: "1")
            ]
        ),
        .target(
            name: "DealRadarCore",
            dependencies: [
                "DealRadarExtensionKit",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/DealRadarCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "DealRadarSync",
            dependencies: ["DealRadarExtensionKit", "DealRadarCore"],
            path: "Sources/DealRadarSync"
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
            dependencies: ["DealRadarCore", "DealRadarSync", "DealRadarMacIngestion"],
            path: "Sources/DealRadar",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "DealRadarEval",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadarEval"
        ),
        .executableTarget(
            name: "DealRadarOps",
            dependencies: ["DealRadarCore", "DealRadarMacIngestion"],
            path: "Sources/DealRadarOps"
        ),
        .testTarget(
            name: "DealRadarTests",
            dependencies: ["DealRadarExtensionKit", "DealRadarCore", "DealRadarSync", "DealRadarMacIngestion", "DealRadarEval"],
            path: "Tests/DealRadarTests"
        )
    ]
)
