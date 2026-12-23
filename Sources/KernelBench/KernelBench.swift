import Foundation
import Grain

#if SILVERGRAIN_ZIG
private struct Generator {
    var state: UInt64 = 0x53494C564552
    mutating func sample(_ extent: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 32) / Double(UInt32.max) * extent
    }
}

private struct Frame {
    let width, height, stride: Int
    let pixels: [UInt8]

    init(_ width: Int, _ height: Int, padding: Int = 0, texture: Bool = false) {
        self.width = width
        self.height = height
        stride = width + padding
        var noise = Generator()
        var data = [UInt8](repeating: 0xA5, count: stride * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x) / Double(width), v = Double(y) / Double(height)
                let ridge = 0.48 + 0.08 * sin(9 * u) + 0.02 * cos(37 * u)
                let sky = 150 + 170 * v + noise.sample(3)
                let ground = 100 - 55 * v + 18 * cos(70 * u + 30 * v) + noise.sample(18)
                let pixel = texture ? noise.sample(256) : (v < ridge ? sky : ground)
                data[y * stride + x] = UInt8(clamping: Int(pixel))
            }
        }
        pixels = data
    }

    func swift() -> Double { Imaging.swiftFocus(pixels, width: width, height: height, stride: stride) }
    func optimized() -> Double { Imaging.optimizedFocus(pixels, width: width, height: height, stride: stride) }
    func zig() throws -> Double { try Imaging.zigFocus(pixels, width: width, height: height, stride: stride) }
}

private func presets() -> [(String, ColourEdits)] {
    var grade = ColourEdits()
    grade.grading["Shadows", default: .init()].hue = 213
    grade.grading["Shadows", default: .init()].saturation = 38
    grade.grading["Highlights", default: .init()].hue = 32
    grade.grading["Highlights", default: .init()].saturation = 24
    var mixed = grade
    mixed.mixer["Orange", default: .init()].hue = -24
    mixed.mixer["Green", default: .init()].saturation = -37
    mixed.mixer["Blue", default: .init()].luminance = 28
    mixed.primaries["Red", default: .init()].hue = 14
    var extreme = ColourEdits()
    extreme.balance = -100
    extreme.blending = 0
    extreme.shadowTint = 100
    extreme.grading["Global", default: .init()].hue = 360
    extreme.grading["Global", default: .init()].saturation = 100
    for (i, name) in ColourEdits.names.enumerated() {
        let sign = i.isMultiple(of: 2) ? 100.0 : -100.0
        extreme.mixer[name, default: .init()].hue = sign
        extreme.mixer[name, default: .init()].saturation = -sign
        extreme.mixer[name, default: .init()].luminance = sign
    }
    var cases = [("neutral", ColourEdits()), ("grade", grade), ("mixed", mixed), ("extreme", extreme)]
    var rng = Generator()
    for index in 1...4 {
        var edit = ColourEdits()
        edit.balance = rng.sample(200) - 100
        edit.blending = rng.sample(100)
        edit.shadowTint = rng.sample(200) - 100
        for name in ColourEdits.names {
            edit.mixer[name, default: .init()].hue = rng.sample(200) - 100
            edit.mixer[name, default: .init()].saturation = rng.sample(200) - 100
            edit.mixer[name, default: .init()].luminance = rng.sample(200) - 100
        }
        for name in ColourEdits.primaryNames {
            edit.primaries[name, default: .init()].hue = rng.sample(200) - 100
            edit.primaries[name, default: .init()].saturation = rng.sample(200) - 100
        }
        for name in ColourEdits.zones {
            edit.grading[name, default: .init()].hue = rng.sample(360)
            edit.grading[name, default: .init()].saturation = rng.sample(100)
            edit.grading[name, default: .init()].luminance = rng.sample(200) - 100
        }
        cases.append(("random-\(index)", edit))
    }
    return cases
}

private let components = 33 * 33 * 33 * 4

private func verify(_ focus: [(String, Frame)], _ cubes: [(String, ColourEdits)]) throws {
    for (name, frame) in focus {
        let baseline = frame.swift()
        for (backend, output) in [("optimized", frame.optimized()), ("zig", try frame.zig())] {
            let difference = abs(baseline - output)
            guard difference <= 1e-10 else { throw Failure("Focus \(name): Swift \(baseline), \(backend) \(output)") }
            print("PASS focus", name, backend, "stride", frame.stride, "abs_error", difference)
        }
    }
    for (name, edit) in cubes {
        let baseline = edit.swiftCube()
        for (backend, output) in [("optimized", edit.optimizedCube()), ("zig", try edit.zigCube())] {
            guard baseline.count == components * MemoryLayout<Float>.stride, baseline.count == output.count else {
                throw Failure("Incorrect RGBA cube size for \(name): Swift \(baseline.count), \(backend) \(output.count)")
            }
            var peak = 0.0
            try baseline.withUnsafeBytes { a in
                try output.withUnsafeBytes { b in
                    for i in 0..<components {
                        let offset = i * MemoryLayout<Float>.stride
                        let x = a.loadUnaligned(fromByteOffset: offset, as: Float.self)
                        let y = b.loadUnaligned(fromByteOffset: offset, as: Float.self)
                        let difference = abs(Double(x) - Double(y))
                        guard difference <= 1e-6 else {
                            throw Failure("Cube \(name), float \(i): Swift \(x), \(backend) \(y)")
                        }
                        peak = max(peak, difference)
                    }
                }
            }
            print("PASS cube", name, backend, "floats", components, "max_abs_error", peak)
        }
    }
}

// Keep each output alive through the second clock read. Observe it outside the
// timed interval, including for warm-ups. All calls include their Swift bridge.
@inline(never)
private func time<T>(_ operation: () throws -> T, observe: (T) -> Double) throws -> (Double, Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let output = try operation()
    let span = start.duration(to: clock.now).components
    let microseconds = Double(span.seconds) * 1e6 + Double(span.attoseconds) / 1e12
    return (microseconds, observe(output))
}

private func benchmark<T>(_ name: String, swift: @escaping () throws -> T,
                          optimized: @escaping () throws -> T, zig: @escaping () throws -> T,
                          observe: (T, Int) -> Double) throws {
    let warmups = 10, runs = 100
    let operations = [swift, optimized, zig]
    var times = Array(repeating: [Double](), count: operations.count)
    var sums = Array(repeating: 0.0, count: operations.count)
    for round in 0..<(warmups + runs) {
        for slot in operations.indices {
            let side = (round + slot) % operations.count
            let (duration, sample) = try time(operations[side]) { observe($0, round) }
            sums[side] += sample
            if round >= warmups { times[side].append(duration) }
        }
    }
    let stats = times.map { values in
        let sorted = values.sorted()
        return ((sorted[runs / 2 - 1] + sorted[runs / 2]) / 2, sorted[(95 * runs + 99) / 100 - 1])
    }
    print(name, runs, stats[0].0, stats[1].0, stats[2].0, stats[0].1, stats[1].1, stats[2].1, sums[0], sums[1], sums[2])
}

private func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.isEmpty || arguments == ["--check-only"] else { throw Failure("Usage: KernelBench [--check-only]") }
    let focus = [("scene-512x341", Frame(512, 341)), ("texture-512x341", Frame(512, 341, texture: true))]
    let cubes = presets()
    try verify(focus + [("tiny", Frame(3, 3)), ("odd", Frame(17, 29, padding: 4)),
                        ("padded", Frame(512, 341, padding: 7, texture: true))], cubes)
    if !arguments.isEmpty { return }
    #if DEBUG
    throw Failure("Use a release build for timing.")
    #else
    print("case runs_per_backend swift_median_us optimized_median_us zig_median_us swift_p95_us optimized_p95_us zig_p95_us swift_sum optimized_sum zig_sum")
    for (name, frame) in focus {
        try benchmark(name, swift: frame.swift, optimized: frame.optimized, zig: frame.zig) { value, _ in value }
    }
    for (name, edit) in cubes {
        try benchmark("cube-" + name, swift: edit.swiftCube, optimized: edit.optimizedCube, zig: edit.zigCube) { data, round in
            // Sample a different RGBA voxel per invocation to keep the generated cube observable.
            let offset = (round * 7919 % (components / 4)) * MemoryLayout<SIMD4<Float>>.stride
            return data.withUnsafeBytes { Double($0.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self).sum()) }
        }
    }
    #endif
}
#endif

@main enum KernelBench {
    static func main() {
        #if SILVERGRAIN_ZIG
        do { try run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
        #else
        FileHandle.standardError.write(Data("Run Scripts/zig.sh bench [--check-only] to enable the Zig kernels.\n".utf8))
        exit(1)
        #endif
    }
}
