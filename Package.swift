// swift-tools-version: 6.0
import PackageDescription

// Zig owns the executable. SwiftPM produces the Apple platform host and tools.
let package = Package(
    name: "Silvergrain",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SilvergrainMac", type: .static, targets: ["Silvergrain"])],
    targets: [
        .systemLibrary(name: "GrainZig", path: "Zig/include"),
        .target(name: "Grain", dependencies: ["GrainZig"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "StudioMetal",
                cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("Metal")]),
        .target(name: "Silvergrain", dependencies: ["Grain", "GrainZig", "StudioMetal"]),
        .executableTarget(name: "Screenshots", dependencies: ["Silvergrain", "Grain"]),
        .executableTarget(name: "RenderPairs", dependencies: ["Grain", "GrainZig"]),
        .executableTarget(name: "KernelBench", dependencies: ["Grain"]),
        .executableTarget(name: "WorkflowBench", dependencies: ["Grain"]),
        // Only the checks themselves skip optimisation. The library they test keeps it.
        .executableTarget(name: "Checks", dependencies: ["Grain", "GrainZig"],
                          swiftSettings: [.unsafeFlags(["-Onone"])])
    ]
)
