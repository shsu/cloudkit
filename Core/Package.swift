// swift-tools-version: 6.4
// Tests for the shared logic: `swift test --parallel`. The Xcode project compiles the same Sources/Core files directly.
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v27), .iOS(.v27)],
    targets: [
        .target(name: "Core", swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "CoreTests", dependencies: ["Core"], swiftSettings: [.defaultIsolation(MainActor.self)]),
    ],
    swiftLanguageModes: [.v6]
)
