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
        .executable(name: "DealRadar", targets: ["DealRadar"])
    ],
    targets: [
        .target(
            name: "DealRadarCore",
            path: "Sources/DealRadarCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "DealRadar",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadar",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "DealRadarTests",
            dependencies: ["DealRadarCore", "DealRadar"],
            path: "Tests/DealRadarTests"
        )
    ]
)
