// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Silvergrain",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Grain"),
        .executableTarget(name: "RenderPairs", dependencies: ["Grain"]),
        .executableTarget(name: "KernelBench", dependencies: ["Grain"]),
        .executableTarget(name: "Silvergrain", dependencies: ["Grain"]),
        .executableTarget(name: "Checks", dependencies: ["Grain"])
    ]
)
