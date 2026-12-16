// swift-tools-version:5.10
import PackageDescription

// Official transcribe.cpp v0.6.0 distribution (macOS and iOS slices). Metal is embedded in the
// arm64 slice; Intel uses CPU. No model downloads or unpinned source builds.
let package = Package(
    name: "TranscribeCppKit",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "TranscribeCppKit", targets: ["TranscribeCppKit"])],
    targets: [
        .binaryTarget(name: "CTranscribe",
                      url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
                      checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"),
        .target(name: "TranscribeCppKit", dependencies: ["CTranscribe"], linkerSettings: [
            .linkedLibrary("c++"), .linkedLibrary("z"),
            .linkedFramework("Accelerate"), .linkedFramework("Foundation"),
            .linkedFramework("Metal"), .linkedFramework("MetalKit"),
        ]),
    ]
)
