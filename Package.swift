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
        .executable(name: "DealRadarEval", targets: ["DealRadarEval"]),
        .executable(name: "DealRadarOps", targets: ["DealRadarOps"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.4.0")
    ],
    targets: [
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
                "CZstdDecompress",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/DealRadarCore",
            resources: [
                .copy("Resources/IssuerLogos")
            ],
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
        .executableTarget(
            name: "DealRadarOps",
            dependencies: ["DealRadarCore"],
            path: "Sources/DealRadarOps"
        ),
        .testTarget(
            name: "DealRadarTests",
            dependencies: ["DealRadarCore", "DealRadarSync", "DealRadar", "DealRadarEval"],
            path: "Tests/DealRadarTests"
        )
    ]
)
