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
        .library(name: "DealRadarCore", targets: ["DealRadarCore"]),
        .library(name: "DealRadarAI", targets: ["DealRadarAI"]),
        .library(name: "DealRadarMacEngine", targets: ["DealRadarMacEngine"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.4.0")
    ],
    targets: [
        // Cross-platform (macOS + iOS) kernel: GRDB + Apple system frameworks ONLY.
        .target(
            name: "DealRadarCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/DealRadarCore",
            resources: [
                .copy("Resources/IssuerLogos")
            ]
        ),
        // Mac-only local AI inference codecs (zero DB handles, zero Keychain).
        .target(
            name: "DealRadarAI",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadarAI"
        ),
        // Mac-only acquisition, airline API refresh, dedup recall, pipeline orchestrator & backups.
        .target(
            name: "DealRadarMacEngine",
            dependencies: ["DealRadarCore", "DealRadarAI"],
            path: "Sources/DealRadarMacEngine",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "DealRadarCoreTests",
            dependencies: ["DealRadarCore"],
            path: "Tests/DealRadarCoreTests"
        ),
        .testTarget(
            name: "DealRadarStep2Tests",
            dependencies: ["DealRadarCore", "DealRadarAI", "DealRadarMacEngine"],
            path: "Tests/DealRadarStep2Tests"
        ),
        .testTarget(
            name: "DealRadarStep3Tests",
            dependencies: ["DealRadarCore", "DealRadarMacEngine"],
            path: "Tests/DealRadarStep3Tests"
        )
    ]
)
