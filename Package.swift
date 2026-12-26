// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenWispr",
    platforms: [
        .macOS("14.2")
    ],
    products: [
        .library(name: "OpenWisprCore", targets: ["OpenWisprCore"]),
        .executable(name: "OpenWispr", targets: ["OpenWisprApp"])
    ],
    dependencies: [
        // STEP-01: GRDB.swift (SQLite WAL + FTS5)
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
        // STEP-04 adds FluidAudio + mlx-swift-lm here.
    ],
    targets: [
        .target(
            name: "OpenWisprCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            resources: [
                .copy("Resources/model-manifest.json")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "OpenWisprApp",
            dependencies: ["OpenWisprCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "OpenWisprCoreTests",
            dependencies: ["OpenWisprCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
