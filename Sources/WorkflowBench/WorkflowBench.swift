import CryptoKit
import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

// Compile this same file against each release. Each run owns a new directory.
// "verify" opens a disposable copy of the other build's synthetic project.
private let width = 3072, height = 2048, steps = 20, warmups = 3
private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// Deterministic chart with colour ramps, hard edges, fine texture and shadows.
private func fixture() throws -> Data {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    var seed: UInt32 = 0x51_1e_72
    for y in 0..<height {
        for x in 0..<width {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Int(seed >> 27) - 16
            let tile = ((x / 13 + y / 17) % 2) * 28
            let i = (y * width + x) * 4
            bytes[i] = UInt8(clamping: x * 230 / width + tile + noise)
            bytes[i + 1] = UInt8(clamping: y * 255 / height + noise)
            bytes[i + 2] = UInt8(clamping: ((x + y) / 5) % 256 - tile + noise)
        }
    }
    let output = NSMutableData()
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: rgb,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw Failure("Cannot create synthetic chart.") }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Failure("Cannot encode synthetic chart.") }
    return output as Data
}

private func edits(_ step: Int) -> Edits {
    let t = Double(step) / Double(steps - 1)
    var result = Edits(), basic = BasicEdits(), colour = ColourEdits(), curves = CurveEdits()
    result.exposure = t - 0.5
    basic.highlights = -20
    basic.shadows = 15
    result.basic = basic
    curves.darks = -12 + t * 10
    curves.lights = 18
    curves.red.place(CurvePoint(0.48, 0.54))
    result.curves = curves
    colour.mixer["Orange", default: .init()].hue = 20 - 40 * t
    colour.mixer["Blue", default: .init()].saturation = 25
    colour.grading["Shadows", default: .init()].hue = 215
    colour.grading["Shadows", default: .init()].saturation = 18
    result.colour = colour
    return result
}

private struct Timing: Codable {
    let samplesMS: [Double]
    let medianMS: Double
    let p95MS: Double
    init(_ samples: [Double]) {
        samplesMS = samples
        let sorted = samples.sorted()
        medianMS = (sorted[(steps - 1) / 2] + sorted[steps / 2]) / 2
        p95MS = sorted[(95 * steps + 99) / 100 - 1]
    }
}

private struct Evidence: Codable, Equatable {
    let source: String
    let focus: Double
    var preview = [String]()
    var jpeg = [String]()
}

// Time through materialisation. Digesting, comparison and file removal are outside the interval.
private func measure<T>(_ operation: (Int) async throws -> T, observe: (T) throws -> Void) async throws -> Timing {
    var samples = [Double]()
    let clock = ContinuousClock()
    for index in -warmups..<steps {
        let start = clock.now
        let result = try await operation((index + steps) % steps)
        let elapsed = start.duration(to: clock.now).components
        if index >= 0 {
            samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            try observe(result)
        }
    }
    return Timing(samples)
}

private func jpegDigest(_ url: URL) throws -> String {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == height,
          let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                 space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let pixels = canvas.data else { throw Failure("Expected full-size JPEG export.") }
    canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return withExtendedLifetime(canvas) { digest(Data(bytesNoCopy: pixels, count: width * height * 4, deallocator: .none)) }
}

private func run(_ directory: URL, verify: Bool) async throws {
    let manager = FileManager.default
    let scratch = manager.temporaryDirectory.appending(path: UUID().uuidString)
    try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: scratch) }
    let source = directory.appending(path: "chart.jpg")
    let project = directory.appending(path: "Bench.silvergrain")
    let evidence = directory.appending(path: "evidence.json")
    let chart = try fixture()
    let copy = scratch.appending(path: "Bench.silvergrain")
    if verify {
        guard try Data(contentsOf: source) == chart else { throw Failure("Synthetic source mismatch.") }
        try manager.copyItem(at: project, to: copy)
    } else {
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try chart.write(to: source, options: .withoutOverwriting)
    }
    let db = try Catalogue.project(verify ? copy : project, cache: scratch, create: !verify)
    let engine = Imaging(previews: db.previews)
    let input = digest(chart)
    var times = [String: Timing]()
    var expected = try await engine.ingest(source)
    expected.rating = 5
    expected.flag = .pick
    expected.albums = ["Selects"]
    expected.edits = edits(steps - 1)
    if !verify { try db.save([expected]) }
    let records = try db.load()
    guard records.count == 1, var photo = records.first, photo.url == source, photo.digest == input,
          photo.width == width, photo.height == height, photo.focus == expected.focus,
          photo.rating == expected.rating, photo.flag == expected.flag, photo.albums == expected.albums,
          photo.edits == expected.edits else { throw Failure("Project round trip failed.") }

    var observed = Evidence(source: input, focus: photo.focus)
    if !verify {
        times["ingest"] = try await measure({ _ in try await engine.ingest(source) }) { frame in
            guard frame.digest == input, frame.focus == expected.focus else { throw Failure("Inconsistent ingest.") }
        }
    }
    times["cachedPreview2048"] = try await measure({ index in
        photo.edits = edits(index)
        let frame = try await engine.preview(photo, edge: 2048)
        guard frame.width == 2048, frame.height == 1365, let pixels = frame.dataProvider?.data else {
            throw Failure("Missing preview pixels.")
        }
        return pixels as Data
    }) { observed.preview.append(digest($0)) }

    var options = ExportOptions()
    var delivery = 0
    times["fullJPEG"] = try await measure({ index in
        photo.edits = edits(index)
        delivery += 1
        options.prefix = "frame-\(delivery)"
        let plan = try options.plan([photo])
        let report = try await engine.deliver(plan[0], folder: scratch, options: options)
        guard let file = report.written.first else { throw Failure("JPEG delivery failed.") }
        return file
    }) { observed.jpeg.append(try jpegDigest($0)) }

    guard Set(observed.preview).count == steps, Set(observed.jpeg).count == steps,
          try Data(contentsOf: source) == chart else { throw Failure("Slider output or source integrity mismatch.") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if verify {
        let reference = try JSONDecoder().decode(Evidence.self, from: Data(contentsOf: evidence))
        guard observed == reference else {
            let previews = zip(observed.preview, reference.preview).filter { $0 == $1 }.count
            let jpegs = zip(observed.jpeg, reference.jpeg).filter { $0 == $1 }.count
            throw Failure("Render mismatch. Matching previews \(previews)/\(steps), JPEGs \(jpegs)/\(steps).")
        }
        print("PASS project, focus, source bytes, \(steps) preview rasters and \(steps) decoded JPEGs")
    } else {
        try encoder.encode(observed).write(to: evidence, options: .withoutOverwriting)
        print(String(decoding: try encoder.encode(times), as: UTF8.self))
    }
}

@main enum WorkflowBench {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 3, ["run", "verify"].contains(CommandLine.arguments[1]) else {
                throw Failure("Usage: WorkflowBench run NEW_DIR | verify EXISTING_DIR")
            }
            let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
            try await run(directory, verify: CommandLine.arguments[1] == "verify")
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
