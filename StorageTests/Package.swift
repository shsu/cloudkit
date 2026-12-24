// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Harness", targets: [
  .target(name: "CloudKit"), .target(name: "CryptoKit"),
  .target(name: "App", dependencies: ["CloudKit", "CryptoKit"], swiftSettings: [.defaultIsolation(MainActor.self)]),
  .testTarget(name: "AppTests", dependencies: ["App","CloudKit"], swiftSettings: [.defaultIsolation(MainActor.self)]),
], swiftLanguageModes: [.v6])
