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
        .library(name: "DealRadarCore", targets: ["DealRadarCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.4.0")
    ],
    targets: [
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
        .testTarget(
            name: "DealRadarCoreTests",
            dependencies: ["DealRadarCore"],
            path: "Tests/DealRadarCoreTests"
        )
    ]
)
