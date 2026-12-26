// swift-tools-version: 6.0
import PackageDescription

// Only Scripts/host.sh timing sets this, in its own build directory.
let timing = Context.environment["SILVERGRAIN_TIMING"] != nil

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
        .target(name: "Silvergrain", dependencies: ["Grain", "GrainZig", "StudioMetal"],
                swiftSettings: timing ? [.define("TIMING")] : []),
        .executableTarget(name: "Screenshots", dependencies: ["Silvergrain", "Grain"]),
        .executableTarget(name: "RenderPairs", dependencies: ["Grain", "GrainZig"]),
        .executableTarget(name: "KernelBench", dependencies: ["Grain"]),
        .executableTarget(name: "WorkflowBench", dependencies: ["Grain"]),
        .executableTarget(name: "Checks", dependencies: ["Grain", "GrainZig"])
    ] + (timing ? [.executableTarget(name: "WindowBench", dependencies: ["Silvergrain", "Grain"])] : [])
)
