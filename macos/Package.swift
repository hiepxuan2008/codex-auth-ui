// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CodexAuthBar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CodexAuthBarCore"),
        .executableTarget(name: "CodexAuthBar", dependencies: ["CodexAuthBarCore"]),
        .testTarget(name: "CodexAuthBarCoreTests", dependencies: ["CodexAuthBarCore"]),
    ]
)
