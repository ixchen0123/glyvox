// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "GlyvoxCore",
    defaultLocalization: "en",
    platforms: [.macOS("15.0"), .iOS("26.0")],
    products: [
        // Keep engine dependencies out of the app preview's JIT linking work.
        .library(name: "GlyvoxCore", type: .dynamic, targets: ["GlyvoxCore"]),
        .executable(name: "glyvox-cli", targets: ["glyvox-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.1.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // No tagged releases; pinned to the revision the app was verified with.
        .package(url: "https://github.com/soniqo/speech-swift", revision: "d655076badd143f99c9ce19642fbea8b643ccc0b"),
        // speech-swift's own MLX; Qwen3TokenConfidence reads decoder logits with it.
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.30.0"),
        .package(path: "../SherpaOnnxKit"),
        .package(path: "../TranscribeCppKit"),
        // Speech recognition only: without these traits FluidAudio leaves out its
        // text to speech, whose pronunciation data comes from eSpeak NG (AD-175).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: []),
    ],
    targets: [
        .target(
            name: "GlyvoxCore",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "SpeakerKit", package: "WhisperKit"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Qwen3ASR", package: "speech-swift"),
                .product(name: "CohereTranscribeASR", package: "speech-swift"),
                .product(name: "AudioCommon", package: "speech-swift"),
                .product(name: "MLX", package: "mlx-swift"),
                // Vendor/ holds macOS slices only; iOS reaches SenseVoice through GGUF.
                .product(name: "SherpaOnnx", package: "SherpaOnnxKit", condition: .when(platforms: [.macOS])),
                .product(name: "TranscribeCppKit", package: "TranscribeCppKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "glyvox-cli",
            dependencies: ["GlyvoxCore"]
        ),
        .testTarget(
            name: "GlyvoxCoreTests",
            dependencies: ["GlyvoxCore"]
        ),
    ],
    // Swift 6 language mode: complete data-race checking is an error, not a warning.
    swiftLanguageModes: [.v6]
)
