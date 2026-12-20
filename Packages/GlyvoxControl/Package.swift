// swift-tools-version:6.2
import PackageDescription

// The command-line protocol shared by the app and the `glyvox` tool. It stays small,
// static and Foundation-only: never add GlyvoxCore or another dependency here.
let package = Package(
    name: "GlyvoxControl",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "GlyvoxControl", type: .static, targets: ["GlyvoxControl"]),
    ],
    targets: [
        .target(name: "GlyvoxControl"),
        .testTarget(name: "GlyvoxControlTests", dependencies: ["GlyvoxControl"]),
    ],
    swiftLanguageModes: [.v6]
)
