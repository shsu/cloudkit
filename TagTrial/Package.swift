// swift-tools-version: 6.4
// A trial of on-device tags and subtitles. It is separate from the app and never opens the vault.
import PackageDescription

let package = Package(
    name: "TagTrial",
    platforms: [.macOS(.v27)],
    targets: [
        .target(name: "Subtitles"),
        .executableTarget(name: "tag-trial", dependencies: ["Subtitles"], swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "SubtitlesTests", dependencies: ["Subtitles"]),
    ],
    swiftLanguageModes: [.v6]
)
