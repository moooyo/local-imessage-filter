// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DealRadar",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "DealRadarCore", targets: ["DealRadarCore"]),
        .library(name: "DealRadarAI", targets: ["DealRadarAI"]),
        .library(name: "DealRadarMacEngine", targets: ["DealRadarMacEngine"]),
        .library(name: "DealRadarMacUI", targets: ["DealRadarMacUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.4.0")
    ],
    targets: [
        // Local Mac kernel: GRDB + Apple system frameworks ONLY.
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
        // Mac-only acquisition, airline API refresh, dedup recall and pipeline orchestration.
        .target(
            name: "DealRadarMacEngine",
            dependencies: ["DealRadarCore", "DealRadarAI"],
            path: "Sources/DealRadarMacEngine",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        // Production macOS SwiftUI workspace, observable store, and Mac runtime binding.
        .target(
            name: "DealRadarMacUI",
            dependencies: ["DealRadarCore", "DealRadarAI", "DealRadarMacEngine"],
            path: "Sources/DealRadarMacUI",
            resources: [
                .copy("Resources/AppIcon.png")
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
            name: "DealRadarMacUITests",
            dependencies: ["DealRadarCore", "DealRadarAI", "DealRadarMacEngine", "DealRadarMacUI"],
            path: "Tests/DealRadarMacUITests",
            resources: [.copy("Snapshots")]
        )
    ]
)
