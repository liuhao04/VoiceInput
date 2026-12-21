// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "ASRFixture", platforms: [.macOS(.v13)], targets: [
    .target(name: "ASRFixture"),
    .testTarget(name: "HandshakeTests", dependencies: ["ASRFixture"])
])
