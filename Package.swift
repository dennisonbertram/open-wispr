// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "OpenWispr",
    platforms: [
        .macOS("14.2"),
        .iOS("26.0")
    ],
    products: [
        .library(name: "OpenWisprKit", targets: ["OpenWisprKit"]),
        .library(name: "OpenWisprCore", targets: ["OpenWisprCore"]),
        .executable(name: "OpenWispr", targets: ["OpenWisprApp"])
    ],
    dependencies: [
        // STEP-01: GRDB.swift (SQLite WAL + FTS5)
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // STEP-04: FluidAudio (Parakeet-TDT-0.6B-v3 + PyAnnote/WeSpeaker CoreML on ANE)
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.9.1"),
        // STEP-04: mlx-swift-lm + pinned mlx-swift (0.31.4 is the last release supporting Swift 6.2 tools)
        .package(url: "https://github.com/ml-explore/mlx-swift-lm.git", exact: "2.31.3"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.31.4")
    ],
    targets: [
        // Code shared with the iPhone app.
        .target(
            name: "OpenWisprKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "FluidAudio", package: "FluidAudio")
            ],
            resources: [
                .copy("Resources/model-manifest.json")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "OpenWisprCore",
            dependencies: [
                "OpenWisprKit",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLX", package: "mlx-swift")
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
        // Measures dictation accuracy and speed. Run it with Scripts/bench.sh.
        .executableTarget(
            name: "DictationBench",
            dependencies: ["OpenWisprCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "OpenWisprCoreTests",
            dependencies: ["OpenWisprCore", "OpenWisprKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
