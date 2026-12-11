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
        .library(name: "DealRadarSync", targets: ["DealRadarSync"]),
        .executable(name: "DealRadar", targets: ["DealRadar"]),
        .executable(name: "DealRadarEval", targets: ["DealRadarEval"])
    ],
    targets: [
        .target(
            name: "DealRadarCore",
            path: "Sources/DealRadarCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "DealRadarSync",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadarSync"
        ),
        .executableTarget(
            name: "DealRadar",
            dependencies: ["DealRadarCore", "DealRadarSync"],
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
        .testTarget(
            name: "DealRadarTests",
            dependencies: ["DealRadarCore", "DealRadarSync", "DealRadar", "DealRadarEval"],
            path: "Tests/DealRadarTests"
        )
    ]
)
