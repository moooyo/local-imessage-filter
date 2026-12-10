// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DealRadar",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "DealRadar", targets: ["DealRadar"])
    ],
    targets: [
        .executableTarget(
            name: "DealRadar",
            path: "Sources/DealRadar",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "DealRadarTests",
            dependencies: ["DealRadar"],
            path: "Tests/DealRadarTests"
        )
    ]
)
